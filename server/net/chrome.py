"""The reader browser: one real Chrome per profile, driven over the DevTools protocol.

A page that needs a browser is read in Chrome's new headless mode with its automation
markers off: there is no window, no Dock icon, and `navigator.webdriver` stays false.
Concurrent jobs on one profile share a thread-safe CDP connection; a dropped connection
evicts its session immediately so later jobs never attach to a dead browser.
"""

from __future__ import annotations

import json
import random
import re
import subprocess
import threading
import time
import urllib.request
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse

import websocket

from net.errors import BrowserError, DnsError
from net.http import fetch_bytes
from net.retry import retrying

PROFILES = Path.home() / "Library" / "Application Support" / "REED" / "digest-profiles"
CHROME = Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
HEADLESS = [
    "--headless=new",
    "--remote-debugging-port=0",
    "--disable-blink-features=AutomationControlled",
    "--no-first-run",
    "--no-default-browser-check",
]
WINDOWED = [
    "--remote-debugging-port=0",
    "--disable-blink-features=AutomationControlled",
    "--no-first-run",
    "--no-default-browser-check",
    "--hide-crash-restore-bubble",
    "--disable-session-crashed-bubble",
    "--window-position=40,60",
    "--window-size=1280,1600",
]
_SETTLE_MS = 10_000


@dataclass
class _PooledSession:
    browser: Browser
    users: int


_LOCKS: dict[str, threading.Lock] = {}
_LOCKS_GUARD = threading.Lock()
_SESSIONS: dict[str, _PooledSession] = {}


def profile(network: str) -> Path:
    return PROFILES / network


def available(network: str) -> bool:
    """A Chrome on this profile is running and answers the DevTools protocol."""
    return endpoint(network) is not None


def endpoint(network: str) -> str | None:
    port_file = profile(network) / "DevToolsActivePort"
    try:
        port = int(port_file.read_text(encoding="utf-8").splitlines()[0])
        with urllib.request.urlopen(f"http://localhost:{port}/json/version", timeout=2) as answer:
            if b"Chrome" in answer.read():
                return f"http://localhost:{port}"
    except (OSError, ValueError, IndexError):
        return None
    return None


def _lock(network: str) -> threading.Lock:
    with _LOCKS_GUARD:
        return _LOCKS.setdefault(network, threading.Lock())


def document_status_from_events(events: list[dict[str, object]]) -> int | None:
    """The HTTP status of the latest Document navigation response in a session's CDP events."""
    for event in reversed(events):
        if event.get("method") != "Network.responseReceived":
            continue
        params = event.get("params")
        if not isinstance(params, dict) or params.get("type") != "Document":
            continue
        response = params.get("response")
        if not isinstance(response, dict):
            continue
        status = response.get("status")
        if isinstance(status, int) and status > 0:
            return status
    return None


class Connection:
    """One thread-safe websocket to the browser, flat protocol: every call names its session."""

    def __init__(self, http: str):
        with urllib.request.urlopen(f"{http}/json/version", timeout=10) as answer:
            version = json.loads(answer.read())
        self.ws = websocket.create_connection(
            version["webSocketDebuggerUrl"],
            timeout=60,
            max_size=256 * 1024 * 1024,
            suppress_origin=True,
        )
        self._lock = threading.Lock()
        self.next_id = 0
        self.events: dict[str, list[dict[str, object]]] = {}

    def call(
        self,
        method: str,
        params: dict[str, object] | None = None,
        session: str | None = None,
        timeout: float = 60,
    ) -> dict[str, object]:
        with self._lock:
            self.next_id += 1
            message_id = self.next_id
            payload: dict[str, object] = {"id": message_id, "method": method, "params": params or {}}
            if session:
                payload["sessionId"] = session
            deadline = time.monotonic() + timeout
            try:
                self.ws.send(json.dumps(payload))
            except (OSError, websocket.WebSocketException) as error:
                raise BrowserError(f"{method}: the browser connection dropped") from error
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise BrowserError(f"{method} timed out")
                self.ws.settimeout(remaining)
                try:
                    reply = json.loads(self.ws.recv())
                except (OSError, ValueError, websocket.WebSocketException) as error:
                    raise BrowserError(f"{method}: the browser connection dropped") from error
                if reply.get("id") == message_id:
                    if "error" in reply:
                        raise BrowserError(f"{method}: {reply['error']}")
                    result = reply.get("result")
                    return result if isinstance(result, dict) else {}
                owner = reply.get("sessionId")
                if owner in self.events and reply.get("method") == "Network.responseReceived":
                    self.events[owner].append(reply)

    def start_navigation(self, session: str) -> None:
        with self._lock:
            self.events[session] = []

    def forget_tab(self, session: str) -> None:
        with self._lock:
            self.events.pop(session, None)

    def snapshot_events(self, session: str) -> list[dict[str, object]]:
        with self._lock:
            return list(self.events.get(session, []))

    def close(self) -> None:
        with self._lock:
            try:
                self.ws.close()
            except (OSError, websocket.WebSocketException):
                return


class Tab:
    """A page of the reader browser."""

    def __init__(self, connection: Connection, background: bool = False):
        self.connection = connection
        target = connection.call("Target.createTarget", {"url": "about:blank", "background": background})
        self.target_id = str(target["targetId"])
        session = connection.call("Target.attachToTarget", {"targetId": self.target_id, "flatten": True})
        self.session = str(session["sessionId"])
        self.call("Page.enable")
        self.call("Network.enable")
        self.call("Runtime.enable")
        agent = self.eval_str("navigator.userAgent")
        if "HeadlessChrome" in agent:
            self.call("Emulation.setUserAgentOverride", {"userAgent": agent.replace("HeadlessChrome", "Chrome")})

    def call(self, method: str, params: dict[str, object] | None = None, timeout: float = 60) -> dict[str, object]:
        return self.connection.call(method, params, session=self.session, timeout=timeout)

    @property
    def url(self) -> str:
        return self.eval_str("location.href")

    def goto(self, url: str, timeout: float = 45) -> None:
        self.connection.start_navigation(self.session)
        try:
            self.call("Page.navigate", {"url": url}, timeout=timeout)
        except BrowserError as error:
            if "net::ERR_ABORTED" not in str(error):
                raise
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                if self.eval_str("document.readyState") in ("interactive", "complete"):
                    return
            except BrowserError:
                time.sleep(0.2)
                continue
            time.sleep(0.2)
        raise BrowserError(f"the page did not load: {url}")

    def document_status(self) -> int | None:
        return document_status_from_events(self.connection.snapshot_events(self.session))

    def settle(self) -> None:
        """Read a script-rendered page once its text has stood still for three seconds."""
        lengths: list[int] = []
        for _ in range(2 * _SETTLE_MS // 500):
            try:
                lengths.append(self.eval_int("document.body ? document.body.innerText.length : 0"))
            except BrowserError:
                lengths.append(-1)
            if len(lengths) > 6 and len(set(lengths[-7:])) == 1:
                return
            time.sleep(0.5)

    def html(self) -> str:
        return self.eval_str("document.documentElement.outerHTML")

    def response_text(self, prefix: str) -> str:
        for event in reversed(self.connection.snapshot_events(self.session)):
            if event.get("method") != "Network.responseReceived":
                continue
            params = event.get("params")
            if isinstance(params, dict) and params["response"]["url"].startswith(prefix):
                response = self.call("Network.getResponseBody", {"requestId": params["requestId"]})
                return str(response["body"])
        return ""

    def render(self, url: str) -> str:
        """The page's HTML once its script-built text stands still, waiting out a bot-challenge interstitial."""
        self.goto(url)
        self.settle()
        for _ in range(3):
            banner = self.eval_str("document.body ? document.body.innerText.slice(0, 300) : ''")
            if "JavaScript is not available" not in banner:
                return self.html()
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                time.sleep(2)
                banner = self.eval_str("document.body ? document.body.innerText.slice(0, 300) : ''")
                if "JavaScript is not available" not in banner:
                    break
            self.settle()
        raise BrowserError(f"the page kept showing a challenge: {url}")

    def eval(self, expression: str) -> object:
        result = self.call("Runtime.evaluate", {"expression": expression, "returnByValue": True})
        details = result.get("exceptionDetails")
        if isinstance(details, dict):
            raise BrowserError(f"the page script failed: {details.get('text')}")
        value = result.get("result")
        return value.get("value") if isinstance(value, dict) else None

    def eval_str(self, expression: str) -> str:
        value = self.eval(expression)
        return value if isinstance(value, str) else ""

    def eval_int(self, expression: str) -> int:
        value = self.eval(expression)
        return int(value) if isinstance(value, (int, float)) else 0

    def wait_for_selector(self, selector: str, timeout: float = 20) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if bool(self.eval(f"!!document.querySelector({json.dumps(selector)})")):
                return
            time.sleep(0.25)
        raise BrowserError(f"the page never showed {selector}")

    def eval_on_selector_all(self, selector: str, function: str) -> list[object]:
        script = f"[...document.querySelectorAll({json.dumps(selector)})].map({function})"
        value = self.eval(script)
        return value if isinstance(value, list) else []

    def wheel(self, delta_y: int) -> None:
        x, y = random.randint(300, 900), random.randint(300, 1100)
        self.call("Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x, "y": y})
        self.call("Input.dispatchMouseEvent", {"type": "mouseWheel", "x": x, "y": y, "deltaX": 0, "deltaY": delta_y})

    def wait_for_timeout(self, milliseconds: float) -> None:
        time.sleep(milliseconds / 1000)

    def crawl(self, steps: int, pause: tuple[float, float] = (0.8, 2.2)) -> None:
        """Scroll a feed or conversation in human-sized steps."""
        for _ in range(steps):
            self.wheel(random.randint(600, 1400))
            time.sleep(random.uniform(*pause))

    def fetch(self, url: str) -> bytes:
        """One request through the profile's cookies, for media a CDN serves only to the logged-in page."""
        result = self.call("Network.getCookies", {"urls": [url]})
        raw_cookies = result.get("cookies")
        cookies = raw_cookies if isinstance(raw_cookies, list) else []
        header = "; ".join(
            f"{cookie['name']}={cookie['value']}"
            for cookie in cookies
            if isinstance(cookie, dict) and "name" in cookie and "value" in cookie
        )
        headers = {"Cookie": header} if header else None
        return fetch_bytes(url, headers=headers)

    def close(self) -> None:
        try:
            self.connection.call("Target.closeTarget", {"targetId": self.target_id}, timeout=10)
        except (BrowserError, OSError):
            return
        finally:
            self.connection.forget_tab(self.session)


class Browser:
    """The running browser of one profile."""

    def __init__(self, network: str, process: subprocess.Popen[bytes] | None, connection: Connection):
        self.network = network
        self.process = process
        self.connection = connection

    def tab(self, background: bool = False) -> Tab:
        return Tab(self.connection, background=background)

    def close(self) -> None:
        """Close the websocket unconditionally; stop the Chrome process when this job started it."""
        if self.process is not None:
            try:
                self.connection.call("Browser.close", timeout=10)
            except (BrowserError, OSError):
                self.connection.close()
                _terminate_process(self.process)
                return
        self.connection.close()
        if self.process is None:
            return
        _terminate_process(self.process)


def _terminate_process(process: subprocess.Popen[bytes]) -> None:
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)


def _spawn(network: str, flags: list[str]) -> tuple[subprocess.Popen[bytes], str]:
    """Start a new Chrome on the profile and wait for its DevTools address; caller holds the profile lock."""
    folder = profile(network)
    folder.mkdir(parents=True, exist_ok=True)
    for stale in ("DevToolsActivePort", "SingletonLock", "SingletonSocket", "SingletonCookie"):
        (folder / stale).unlink(missing_ok=True)
    process = subprocess.Popen(
        [str(CHROME), f"--user-data-dir={folder}", *flags],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        return process, _wait_for_endpoint(network)
    except BaseException:
        _terminate_process(process)
        raise


def _launch(network: str) -> Browser:
    process, http = _spawn(network, HEADLESS)
    try:
        return Browser(network, process, Connection(http))
    except BaseException:
        _terminate_process(process)
        raise


def ensure(network: str, headed: bool = False) -> Browser:
    """Return the running browser of the profile, launching it when absent."""
    if headed:
        return _launch_headed(network)
    with _lock(network):
        pooled = _SESSIONS.get(network)
        if pooled is None:
            existing = endpoint(network)
            browser = Browser(network, None, Connection(existing)) if existing else _launch(network)
            pooled = _PooledSession(browser=browser, users=0)
            _SESSIONS[network] = pooled
        pooled.users += 1
        return pooled.browser


def _launch_headed(network: str) -> Browser:
    """A visible Chrome for a login; refuses to start on a profile a browser already owns."""
    with _lock(network):
        if endpoint(network) is not None:
            raise BrowserError(f"a reader browser is already running on the {network} profile")
        process, http = _spawn(network, WINDOWED)
    try:
        return Browser(network, process, Connection(http))
    except BaseException:
        _terminate_process(process)
        raise


def _wait_for_endpoint(network: str, timeout: float = 30) -> str:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        found = endpoint(network)
        if found:
            return found
        time.sleep(0.3)
    raise BrowserError(f"Chrome did not open its DevTools port for the {network} profile")


def _release(network: str, browser: Browser) -> None:
    to_close: Browser | None = None
    with _lock(network):
        pooled = _SESSIONS.get(network)
        if pooled is None or pooled.browser is not browser:
            return
        if pooled.users <= 1:
            del _SESSIONS[network]
            to_close = browser
        else:
            pooled.users -= 1
    if to_close is not None:
        to_close.close()


def _evict(network: str, browser: Browser) -> None:
    """Remove a broken browser session immediately regardless of refcount so retries start fresh."""
    evicted = False
    with _lock(network):
        pooled = _SESSIONS.get(network)
        if pooled is not None and pooled.browser is browser:
            del _SESSIONS[network]
            evicted = True
    if evicted:
        browser.close()


_ERROR_CODE_RE = re.compile(r"\b(ERR_[A-Z0-9_]+)\b")


def check_error_page(page: str, url: str) -> None:
    if 'id="main-frame-error"' not in page:
        return
    match = _ERROR_CODE_RE.search(page)
    code = match.group(1) if match else ""
    if code == "ERR_NAME_NOT_RESOLVED":
        raise DnsError(urlparse(url).hostname or url, code)
    if code:
        raise BrowserError(f"the browser could not open {url} ({code})")
    raise BrowserError(f"the browser could not open {url}")


@contextmanager
def job(network: str) -> Iterator[Tab]:
    """One tab of the profile's headless browser.

    Concurrent jobs share one browser; the last job closes the browser it started.
    A session whose connection dropped is evicted immediately and the job retries once
    on a fresh browser.
    """
    def open_tab() -> tuple[Browser, Tab]:
        browser = ensure(network)
        try:
            return browser, browser.tab()
        except (OSError, BrowserError):
            _evict(network, browser)
            raise

    session, tab = retrying(open_tab, attempts=2, pauses=(), exceptions=(OSError, BrowserError))
    broken = False
    try:
        yield tab
    except BrowserError as error:
        if "the browser connection dropped" in str(error):
            broken = True
        raise
    finally:
        try:
            if not broken:
                tab.close()
        finally:
            if broken:
                _evict(network, session)
            else:
                _release(network, session)
