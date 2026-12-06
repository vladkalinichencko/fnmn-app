"""Typed fetch errors at the network and browser boundary.

Every HTTP or Chrome failure crosses into the domain as one of these classes, so
adapters catch `FetchError` instead of blind `Exception` and can distinguish a
dead domain from a bot block.
"""

from __future__ import annotations


class FetchError(OSError):
    @property
    def may_need_browser(self) -> bool:
        return False


class DnsError(FetchError):
    def __init__(self, host: str, detail: str = ""):
        self.host = host
        self.detail = detail
        message = f"could not resolve host {host}"
        if detail:
            message = f"{message}: {detail}"
        super().__init__(message)


class NetworkError(FetchError):
    @property
    def may_need_browser(self) -> bool:
        return True


class HttpStatusError(FetchError):
    def __init__(self, status: int, url: str):
        self.status = status
        self.url = url
        super().__init__(f"HTTP {status} for {url}")

    @property
    def may_need_browser(self) -> bool:
        return self.status in {401, 403, 406, 429, 451} or self.status >= 500


class SizeLimitError(FetchError):
    def __init__(self, limit: int):
        self.limit = limit
        super().__init__(f"the answer is larger than the {limit} byte limit")


class BrowserError(FetchError):
    pass
