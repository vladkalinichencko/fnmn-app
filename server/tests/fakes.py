from contextlib import contextmanager

from net.errors import BrowserError
from net.web import Web


def web(text=lambda url: "", bytes=lambda url: b"", rendered=None, browser=None) -> Web:
    """A Web made of plain functions; Chrome refuses unless a test supplies it."""
    def no_browser(url):
        raise BrowserError("no browser in tests")

    @contextmanager
    def no_profile(network):
        raise BrowserError("no browser in tests")
        yield

    return Web(text=text, bytes=bytes, page=text, rendered=rendered or no_browser, browser=browser or no_profile)
