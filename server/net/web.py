"""The one network and browser port passed to every adapter and digest source.

`page` is pure HTTP; `rendered` is an explicit Chrome pass; `browser` opens a tab
on a named logged-in profile. Hidden HTTP-to-browser fallback loops are forbidden here
so each adapter owns its exact escalation policy.
"""

from __future__ import annotations

from collections.abc import Callable
from contextlib import AbstractContextManager
from dataclasses import dataclass

from net import chrome, http
from net.errors import HttpStatusError
from net.retry import retrying


@dataclass(frozen=True)
class Web:
    text: Callable[[str], str]
    bytes: Callable[[str], bytes]
    page: Callable[[str], str]
    rendered: Callable[[str], str]
    browser: Callable[[str], AbstractContextManager[chrome.Tab]] = chrome.job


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
    """Open the page in headless Chrome on the `web` profile, delegating retries to `net.retry`."""
    return retrying(lambda: _rendered_once(url), attempts=2, pauses=(1.5,))


LIVE = Web(
    text=http.fetch_text,
    bytes=http.fetch_bytes,
    page=http.fetch_page,
    rendered=_rendered,
    browser=chrome.job,
)
