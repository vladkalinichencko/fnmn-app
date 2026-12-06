"""Regression tests for thread safety, CDP parsing, and browser lifecycle in `net.chrome`."""

from __future__ import annotations

import json
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from net import chrome
from net.errors import BrowserError, DnsError


class FakeSocket:
    """Simulates a single CDP WebSocket that blows up if two threads overlap send and recv."""

    def __init__(self):
        self.active = False
        self.pending: list[int] = []
        self.closed = False

    def send(self, raw: str) -> None:
        if self.active:
            raise AssertionError("concurrent send on unguarded websocket")
        self.active = True
        payload = json.loads(raw)
        self.pending.append(payload["id"])
        time.sleep(0.02)

    def settimeout(self, timeout: float) -> None:
        pass

    def recv(self) -> str:
        if not self.pending:
            raise AssertionError("recv without matching send")
        message_id = self.pending.pop(0)
        self.active = False
        return json.dumps({"id": message_id, "result": {"echo": message_id}})

    def close(self) -> None:
        self.closed = True


class ChromeTests(unittest.TestCase):
    def test_document_status_reads_type_from_cdp_params_not_response(self):
        events: list[dict[str, object]] = [
            {
                "method": "Network.responseReceived",
                "params": {"type": "Document", "response": {"status": 503, "url": "https://example.com"}},
            },
            {
                "method": "Network.responseReceived",
                "params": {"type": "Image", "response": {"status": 200, "url": "https://example.com/a.png"}},
            },
        ]
        self.assertEqual(chrome.document_status_from_events(events), 503)

    def test_concurrent_cdp_calls_serialize_without_dropping_replies(self):
        connection = chrome.Connection.__new__(chrome.Connection)
        connection.ws = FakeSocket()
        connection._lock = threading.Lock()
        connection.next_id = 0
        connection.events = {}

        results: list[dict[str, object]] = []
        errors: list[BaseException] = []

        def worker(index: int) -> None:
            try:
                results.append(connection.call("Runtime.evaluate", {"n": index}))
            except (AssertionError, BrowserError, OSError) as error:
                errors.append(error)

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(6)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()

        self.assertEqual(errors, [])
        self.assertEqual(sorted(item["echo"] for item in results), [1, 2, 3, 4, 5, 6])

    def test_browser_close_closes_websocket_even_when_attached_to_existing_chrome(self):
        connection = MagicMock()
        browser = chrome.Browser("web", None, connection)
        browser.close()
        connection.close.assert_called_once()

    def test_broken_session_is_evicted_immediately_even_with_multiple_users(self):
        dead_browser = MagicMock()
        dead_browser.tab.side_effect = BrowserError("Target.createTarget: the browser connection dropped")
        fresh_tab = MagicMock()
        fresh_browser = MagicMock()
        fresh_browser.tab.return_value = fresh_tab

        with (
            patch.dict(chrome._SESSIONS, {"web": chrome._PooledSession(browser=dead_browser, users=2)}, clear=True),
            patch("net.chrome.endpoint", return_value=None),
            patch("net.chrome._launch", return_value=fresh_browser),
            chrome.job("web") as tab,
        ):
            self.assertIs(tab, fresh_tab)

        dead_browser.close.assert_called_once()
        fresh_browser.close.assert_called_once()

    def test_spawn_timeout_terminates_the_leaked_chrome_process(self):
        fake_process = MagicMock()
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("net.chrome.PROFILES", Path(folder)),
            patch("net.chrome.subprocess.Popen", return_value=fake_process),
            patch("net.chrome._wait_for_endpoint", side_effect=BrowserError("timed out")),
            patch("net.chrome._terminate_process") as terminate,
            self.assertRaises(BrowserError),
        ):
            chrome._spawn("web", chrome.HEADLESS)
        terminate.assert_called_once_with(fake_process)

    def test_error_page_with_dns_failure_raises_dns_error(self):
        page = '<html><body><div id="main-frame-error">ERR_NAME_NOT_RESOLVED</div></body></html>'
        with self.assertRaises(DnsError) as caught:
            chrome.check_error_page(page, "https://minjunes.ai/posts/sleep/index.html")
        self.assertEqual(caught.exception.host, "minjunes.ai")


if __name__ == "__main__":
    unittest.main()
