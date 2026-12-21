import socket
import unittest
from contextlib import contextmanager
from unittest.mock import patch

import httpx

from net import http, web
from net.errors import BrowserError, DnsError, HttpStatusError, NetworkError, SizeLimitError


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
        with patch("net.retry.time.sleep"), self.assertRaises(BrowserError):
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

    def test_browser_error_retries_through_shared_retry_and_surfaces_chrome_code(self):
        tabs = iter([
            FakeTab('<html><body><div id="main-frame-error">ERR_TIMED_OUT</div></body></html>'),
            FakeTab("<html><head></head><body>recovered</body></html>"),
        ])

        @contextmanager
        def fake_job(_network: str):
            yield next(tabs)

        with patch("net.web.chrome.job", side_effect=fake_job) as job, patch("net.retry.time.sleep") as sleep:
            page = web._rendered("https://example.com")
        self.assertIn("recovered", page)
        self.assertEqual(job.call_count, 2)
        sleep.assert_called_once()

    def test_browser_error_keeps_chrome_code_when_retries_exhaust(self):
        tab = FakeTab('<html><body><div id="main-frame-error">ERR_TIMED_OUT</div></body></html>')
        with patch("net.retry.time.sleep") as sleep, self.assertRaises(BrowserError) as caught:
            self.rendered(tab)
        self.assertIn("ERR_TIMED_OUT", str(caught.exception))
        sleep.assert_called_once()

    def test_dns_browser_error_does_not_retry(self):
        tab = FakeTab('<html><body><div id="main-frame-error">ERR_NAME_NOT_RESOLVED</div></body></html>')
        with patch("net.web.chrome.job") as job, patch("net.retry.time.sleep") as sleep:
            job.return_value.__enter__.return_value = tab
            with self.assertRaises(DnsError):
                web._rendered("https://example.com")
        self.assertEqual(job.call_count, 1)
        sleep.assert_not_called()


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

    def test_stream_retries_transient_timeout_and_succeeds(self):
        request = httpx.Request("GET", "https://example.com")
        ok = httpx.Response(200, request=request, content=b"hello")
        calls = 0

        @contextmanager
        def fake_stream(*args, **kwargs):
            nonlocal calls
            calls += 1
            if calls == 1:
                raise httpx.ConnectTimeout("The handshake operation timed out")
            yield ok

        with patch("net.http.httpx.stream", side_effect=fake_stream), patch("net.retry.time.sleep") as sleep:
            data, final_url, _ = http.stream("https://example.com")
        self.assertEqual(data, b"hello")
        self.assertEqual(final_url, "https://example.com")
        self.assertEqual(calls, 2)
        sleep.assert_called_once()

    def test_stream_retries_http_503_and_does_not_retry_404_or_size_limit(self):
        request = httpx.Request("GET", "https://example.com")
        unavailable = httpx.Response(503, request=request)
        ok = httpx.Response(200, request=request, content=b"ok")
        responses = iter([unavailable, ok])

        @contextmanager
        def fake_stream(*args, **kwargs):
            yield next(responses)

        with patch("net.http.httpx.stream", side_effect=fake_stream), patch("net.retry.time.sleep") as sleep:
            data, _, _ = http.stream("https://example.com")
        self.assertEqual(data, b"ok")
        sleep.assert_called_once()

        not_found = httpx.Response(404, request=request)

        @contextmanager
        def always_404(*args, **kwargs):
            yield not_found

        with (
            patch("net.http.httpx.stream", side_effect=always_404) as mocked,
            patch("net.retry.time.sleep") as sleep_404,
            self.assertRaises(HttpStatusError) as caught,
        ):
            http.stream("https://example.com")
        self.assertEqual(caught.exception.status, 404)
        self.assertEqual(mocked.call_count, 1)
        sleep_404.assert_not_called()

        huge = httpx.Response(200, request=request, headers={"content-length": "9999"})

        @contextmanager
        def always_huge(*args, **kwargs):
            yield huge

        with (
            patch("net.http.httpx.stream", side_effect=always_huge) as mocked_huge,
            patch("net.retry.time.sleep") as sleep_huge,
            self.assertRaises(SizeLimitError),
        ):
            http.stream("https://example.com", limit=100)
        self.assertEqual(mocked_huge.call_count, 1)
        sleep_huge.assert_not_called()

        chunks = iter([b"1234", b"5", b"unused"])
        with self.assertRaises(SizeLimitError):
            http.read_bounded(httpx.Response(200, content=chunks), limit=4)
        self.assertEqual(next(chunks), b"unused")


if __name__ == "__main__":
    unittest.main()
