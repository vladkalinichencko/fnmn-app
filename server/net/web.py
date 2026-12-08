"""The one network and browser port passed to every adapter and digest source.

`page` is pure HTTP; `rendered` is an explicit Chrome pass; `browser` opens a tab
on a named logged-in profile. Hidden HTTP-to-browser fallback loops are forbidden here
so each adapter owns its exact escalation policy.
"""

from __future__ import annotations

import time
from collections.abc import Callable
from contextlib import AbstractContextManager
from dataclasses import dataclass

from net import chrome, http
from net.errors import BrowserError, HttpStatusError

TRANSIENT_BROWSER_ERRORS = (
    "ERR_TIMED_OUT",
    "ERR_CONNECTION_TIMED_OUT",
    "ERR_CONNECTION_RESET",
    "ERR_CONNECTION_CLOSED",
    "ERR_NETWORK_CHANGED",
    "the browser connection dropped",
)
RENDERED_RETRY_PAUSE = 1.5


@dataclass(frozen=True)
class Web:
    text: Callable[[str], str]
    bytes: Callable[[str], bytes]
    page: Callable[[str], str]
    rendered: Callable[[str], str]
    browser: Callable[[str], AbstractContextManager[chrome.Tab]] = chrome.job


def _is_transient_browser_error(error: BrowserError) -> bool:
    detail = str(error)
    return any(marker in detail for marker in TRANSIENT_BROWSER_ERRORS)


def _rendered_once(url: str) -> str:
    with chrome.job("web") as tab:
        tab.goto(url)
        tab.settle()
        status = tab.document_status()
        if status and status >= 400:
            raise HttpStatusError(status, tab.url or url)
        page = tab.html()
        chrome.check_error_page(page, url)
        return http.with_base(page, tab.url or url)


def _rendered(url: str) -> str:
    """Open the page in headless Chrome on the `web` profile and retry once on transient network drops."""
    for attempt in range(2):
        try:
            return _rendered_once(url)
        except BrowserError as error:
            if attempt == 0 and _is_transient_browser_error(error):
                time.sleep(RENDERED_RETRY_PAUSE)
                continue
            raise
        except HttpStatusError as error:
            if attempt == 0 and error.status in http.RETRYABLE_STATUSES:
                time.sleep(RENDERED_RETRY_PAUSE)
                continue
            raise
    raise BrowserError(f"the browser could not open {url}")


LIVE = Web(
    text=http.fetch_text,
    bytes=http.fetch_bytes,
    page=http.fetch_page,
    rendered=_rendered,
    browser=chrome.job,
)
