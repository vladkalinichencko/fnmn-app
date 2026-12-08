"""Bounded HTTP client: the only module in the live server that talks to httpx."""

from __future__ import annotations

import re
import socket
import time
from html import escape
from urllib.parse import urlparse

import httpx

from net.errors import DnsError, FetchError, HttpStatusError, NetworkError, SizeLimitError

USER_AGENT = "REED/1.0 (https://github.com/vladkalinichencko/reed-app) article reader"
MAX_BYTES = 500 * 1024 * 1024
RETRYABLE_STATUSES = frozenset({429, 502, 503, 504})
RETRY_PAUSES = (1.0, 3.0)


def read_bounded(response: httpx.Response, limit: int = MAX_BYTES) -> bytes:
    """The whole body of a streamed response, refused as soon as it proves larger than the limit."""
    declared = response.headers.get("content-length")
    if declared and declared.isdigit() and int(declared) > limit:
        raise SizeLimitError(limit)
    chunks: list[bytes] = []
    size = 0
    for chunk in response.iter_bytes():
        size += len(chunk)
        if size > limit:
            raise SizeLimitError(limit)
        chunks.append(chunk)
    return b"".join(chunks)


def stream(
    url: str,
    headers: dict[str, str] | None = None,
    timeout: float = 30,
    limit: int = MAX_BYTES,
    retries: int = len(RETRY_PAUSES),
) -> tuple[bytes, str, str | None]:
    """Return `(body, final_url, charset)` for one GET, retrying transient drops and 429/502/503/504."""
    merged = {"User-Agent": USER_AGENT}
    if headers:
        merged.update(headers)
    attempts = max(retries, 0) + 1
    for attempt in range(attempts):
        try:
            with httpx.stream("GET", url, follow_redirects=True, timeout=timeout, headers=merged) as response:
                response.raise_for_status()
                return read_bounded(response, limit=limit), str(response.url), response.charset_encoding
        except FetchError:
            raise
        except httpx.HTTPStatusError as error:
            final = str(error.response.url) if error.response is not None else url
            status = error.response.status_code if error.response is not None else 0
            if status in RETRYABLE_STATUSES and attempt + 1 < attempts:
                time.sleep(RETRY_PAUSES[min(attempt, len(RETRY_PAUSES) - 1)])
                continue
            raise HttpStatusError(status, final) from error
        except httpx.HTTPError as error:
            dns = _dns_cause(error)
            if dns is not None:
                host = urlparse(url).hostname or url
                raise DnsError(host, str(dns)) from error
            if attempt + 1 < attempts:
                time.sleep(RETRY_PAUSES[min(attempt, len(RETRY_PAUSES) - 1)])
                continue
            raise NetworkError(str(error)) from error
        except socket.gaierror as error:
            host = urlparse(url).hostname or url
            raise DnsError(host, str(error)) from error
        except OSError as error:
            if attempt + 1 < attempts:
                time.sleep(RETRY_PAUSES[min(attempt, len(RETRY_PAUSES) - 1)])
                continue
            raise NetworkError(str(error)) from error
    raise NetworkError(f"failed to fetch {url}")


def fetch_text(url: str) -> str:
    data, _, charset = stream(url)
    return decode_body(data, charset)


def fetch_bytes(url: str, headers: dict[str, str] | None = None) -> bytes:
    return stream(url, headers=headers)[0]


def fetch_page(url: str) -> str:
    data, final, charset = stream(url)
    return with_base(decode_body(data, charset), final)


def decode_body(data: bytes, charset: str | None) -> str:
    return data.decode(charset or "utf-8", errors="replace")


def with_base(source: str, url: str) -> str:
    """Pin relative addresses to the address the page was finally served from."""
    if re.search(r"<base\s[^>]*href", source, re.IGNORECASE):
        return source
    tag = f'<base href="{escape(url, quote=True)}">'
    head = re.search(r"<head(?:\s[^>]*)?>", source, re.IGNORECASE)
    if head:
        return source[: head.end()] + tag + source[head.end() :]
    declaration = re.match(r"\s*<\?xml[^>]*\?>", source)
    at = declaration.end() if declaration else 0
    return source[:at] + tag + source[at:]


def _dns_cause(error: BaseException) -> socket.gaierror | None:
    seen: set[int] = set()
    current: BaseException | None = error
    while current is not None and id(current) not in seen:
        seen.add(id(current))
        if isinstance(current, socket.gaierror):
            return current
        current = current.__cause__ or current.__context__
    return None
