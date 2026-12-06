import socket
import unittest
from unittest.mock import patch

import httpx

from net import http, web
from net.errors import BrowserError, DnsError, HttpStatusError, NetworkError


class FakeTab:
    def __init__(self, page: str, status: int | None = None):
        self.page = page
        self.status = status
        self.url = "https://example.com/final"

    def goto(self, url: str) -> None:
        pass

    def settle(self) -> None:
        pass

    def document_status(self) -> int | None:
        return self.status

    def html(self) -> str:
        return self.page


class RenderedTests(unittest.TestCase):
    def rendered(self, tab: FakeTab) -> str:
        job = patch("net.web.chrome.job")
        mock = job.start()
        self.addCleanup(job.stop)
        mock.return_value.__enter__.return_value = tab
        return web._rendered("https://example.com")

    def test_a_browser_error_page_raises_browser_error(self):
        tab = FakeTab('<html><body><div id="main-frame-error">dino</div></body></html>')
        with self.assertRaises(BrowserError):
            self.rendered(tab)

    def test_a_browser_dns_error_page_raises_dns_error(self):
        tab = FakeTab('<html><body><div id="main-frame-error">ERR_NAME_NOT_RESOLVED</div></body></html>')
        with self.assertRaises(DnsError):
            self.rendered(tab)

    def test_an_http_error_status_raises_http_status_error(self):
        with self.assertRaises(HttpStatusError) as caught:
            self.rendered(FakeTab("<html></html>", status=404))
        self.assertEqual(caught.exception.status, 404)

    def test_a_page_comes_back_pinned_to_its_final_address(self):
        page = self.rendered(FakeTab("<html><head></head><body>text</body></html>"))
        self.assertIn('<base href="https://example.com/final">', page)


class HttpPortTests(unittest.TestCase):
    def test_live_page_is_pure_http_and_never_opens_chrome(self):
        with (
            patch("net.http.stream", side_effect=HttpStatusError(503, "https://example.com")),
            patch("net.web._rendered") as rendered,
        ):
            with self.assertRaises(HttpStatusError):
                web.LIVE.page("https://example.com")
            rendered.assert_not_called()

    def test_dns_connect_error_maps_to_dns_error(self):
        cause = socket.gaierror(8, "nodename nor servname provided, or not known")
        error = httpx.ConnectError("dns failed")
        error.__cause__ = cause
        with patch("net.http.httpx.stream", side_effect=error), self.assertRaises(DnsError) as caught:
            http.stream("https://minjunes.ai/posts/sleep/index.html")
        self.assertFalse(caught.exception.may_need_browser)
        self.assertEqual(caught.exception.host, "minjunes.ai")

    def test_http_status_classifies_browser_escalation(self):
        self.assertTrue(HttpStatusError(503, "https://example.com").may_need_browser)
        self.assertTrue(HttpStatusError(403, "https://example.com").may_need_browser)
        self.assertTrue(HttpStatusError(429, "https://example.com").may_need_browser)
        self.assertFalse(HttpStatusError(404, "https://example.com").may_need_browser)
        self.assertFalse(HttpStatusError(410, "https://example.com").may_need_browser)
        self.assertTrue(NetworkError("tls timeout").may_need_browser)


if __name__ == "__main__":
    unittest.main()
