"""A web page as one Markdown document with its pictures and videos as files.

Fetches plain HTTP first and escalates to Chrome only when HTTP is refused with a
bot-block or server error, or when the HTML is an empty script shell without prose.
DNS failures and 404/410 responses never open Chrome.
"""

from __future__ import annotations

import re
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urldefrag, urlparse

from lxml import html
from lxml.etree import LxmlError

from adapters.html_markdown import article_markdown
from markdown import page_title
from net.errors import FetchError, HttpStatusError
from net.web import Web
from package import Document, Hub, ImportFailure, Report, UserIssue
from publisher import publisher_of
from sources import source_kind

_FRAME_DEPTH = 2
_ERROR_TITLE = re.compile(r"^(?:[45]\d\d(?:\s|$)|not found$|page not found$)", re.IGNORECASE)
_HUB_SEGMENTS = {"blog", "posts", "articles", "essays", "writing", "archive", "notes", "publications"}


def is_hub_url(url: str) -> bool:
    parsed = urlparse(url)
    host = (parsed.hostname or "").lower()
    parts = [part for part in parsed.path.split("/") if part]
    if not parts:
        return True
    if host.endswith("substack.com") and len(parts) == 1 and parts[0].startswith("@"):
        return True
    return len(parts) == 1 and parts[0].lower() in _HUB_SEGMENTS


def _looks_like_hub(url: str, markdown: str) -> bool:
    if not is_hub_url(url):
        return False
    stripped = markdown.strip()
    if not stripped or not _has_prose(stripped):
        return True
    lines = [line.strip() for line in stripped.splitlines() if line.strip() and not line.strip().startswith("#")]
    if not lines:
        return True
    link_lines = sum(1 for line in lines if re.search(r"\[[^\]]+\]\(https?://", line))
    return len(lines) >= 4 and link_lines / len(lines) >= 0.7


def read(url: str, web: Web, report: Report) -> Document | Hub:
    report("fetchingPage", None, None)
    source, markdown, assets = _readable_page(url, web)
    if _looks_like_hub(url, markdown):
        parsed = html.fromstring(re.sub(r"^\s*<\?xml[^>]*\?>", "", source, count=1))
        raw_title = next(iter(parsed.xpath("//meta[@property='og:title']/@content")), "").strip()
        raw_title = raw_title or parsed.xpath("string(//title)").strip()
        cleaned = page_title(raw_title) if raw_title else ""
        if cleaned and _ERROR_TITLE.match(cleaned):
            raise ImportFailure("fetchingPage", f"the page answers with an error page: {cleaned}")
        host = urlparse(url).netloc
        name = cleaned or host
        return Hub(title=name, url=url, publisher={"name": name, "homepage": url})
    content = document(source, markdown, assets, web, report)
    if _is_error_page(content):
        raise ImportFailure("fetchingPage", f"the page answers with an error page: {content.title}")
    content.publisher = publisher_of(url, source, web)
    return content


def _is_error_page(content: Document) -> bool:
    title_text = (content.title or "").strip()
    return bool(_ERROR_TITLE.match(title_text)) and len(content.markdown.strip()) < 500


def title(url: str, web: Web) -> str | None:
    """The page's own name for a link that stays a link; a page that does not answer leaves it nameless."""
    try:
        source = web.page(url)
        parsed = html.fromstring(re.sub(r"^\s*<\?xml[^>]*\?>", "", source, count=1))
    except (OSError, ValueError, LxmlError):
        return None
    found = next(iter(parsed.xpath("//meta[@property='og:title']/@content")), "").strip()
    found = found or parsed.xpath("string(//title)").strip()
    cleaned = page_title(found)
    return None if _ERROR_TITLE.match(cleaned) else cleaned or None


def document(source: str, markdown: str, assets: dict[str, str], web: Web, report: Report) -> Document:
    """A page already turned into Markdown, with the pictures and videos it names; one the web no longer
    serves leaves the text and records a structured warning."""
    parsed = html.fromstring(re.sub(r"^\s*<\?xml[^>]*\?>", "", source, count=1))
    page_heading = parsed.xpath("string(//title)").strip() or None
    author = next(iter(parsed.xpath("//meta[@name='author']/@content")), None)
    return with_assets(Document(markdown, page_heading, author), assets, web, report)


def with_assets(content: Document, assets: dict[str, str], web: Web, report: Report) -> Document:
    report("fetchingAssets", 0, len(assets))
    failed_assets: list[str] = []
    with ThreadPoolExecutor(max_workers=4) as pool:
        fetched = {path: pool.submit(web.bytes, asset_url) for path, asset_url in assets.items()}
        for done, (path, future) in enumerate(fetched.items(), 1):
            try:
                content.files[path] = future.result()
            except (OSError, ValueError) as error:
                content.markdown = _without_asset(content.markdown, path, error)
                failed_assets.append(f"{assets[path]}: {error}")
            report("fetchingAssets", done, len(assets))
    if failed_assets:
        content.warnings += (
            UserIssue(
                code="assets_unavailable",
                summary="Some images could not be loaded",
                detail="; ".join(failed_assets),
                retry_action="retry_import",
            ),
        )
    return content


def _readable_page(url: str, web: Web, depth: int = 0) -> tuple[str, str, dict[str, str]]:
    """Read over plain HTTP first; open Chrome only on HTTP refusal or an empty JS shell.
    A page that is only a frame around another page is read from that inner page."""
    source, markdown, assets = _fetch_readable(url, web)
    if not _has_prose(markdown) and (framed := _inside_frame(source, url, web, depth)):
        return framed
    return source, markdown, assets


def _fetch_readable(url: str, web: Web) -> tuple[str, str, dict[str, str]]:
    try:
        source = web.page(url)
    except OSError as http_error:
        if isinstance(http_error, FetchError) and not http_error.may_need_browser:
            raise ImportFailure("fetchingPage", str(http_error)) from http_error
        try:
            source = web.rendered(url)
        except OSError as browser_error:
            cause = http_error if isinstance(http_error, HttpStatusError) else browser_error
            raise ImportFailure("fetchingPage", f"{http_error}; Chrome: {browser_error}") from cause
        markdown, assets = article_markdown(source, url)
        return source, markdown, assets

    markdown, assets = article_markdown(source, url)
    if _has_prose(markdown):
        return source, markdown, assets
    try:
        rendered = web.rendered(url)
    except OSError:
        return source, markdown, assets
    rendered_markdown, rendered_assets = article_markdown(rendered, url)
    if _has_prose(rendered_markdown):
        return rendered, rendered_markdown, rendered_assets
    return source, markdown, assets


def _inside_frame(source: str, url: str, web: Web, depth: int) -> tuple[str, str, dict[str, str]] | None:
    if depth >= _FRAME_DEPTH:
        return None
    address = _page_frame(source, url)
    if address is None:
        return None
    try:
        return _readable_page(address, web, depth + 1)
    except ImportFailure:
        return None


def _page_frame(source: str, url: str) -> str | None:
    """The first frame that shows another web page to the reader: not a hidden tracker, not a video player."""
    parsed = html.fromstring(re.sub(r"^\s*<\?xml[^>]*\?>", "", source, count=1), base_url=url)
    parsed.make_links_absolute(url, resolve_base_href=True, handle_failures="ignore")
    for frame in parsed.iter("iframe"):
        address = (frame.get("src") or "").strip()
        if source_kind(address) != "web" or urldefrag(address).url == urldefrag(url).url:
            continue
        if not _hidden(frame):
            return address
    return None


def _hidden(frame) -> bool:
    for node in (frame, *frame.iterancestors()):
        style = re.sub(r"\s+", "", (node.get("style") or "").lower())
        if "display:none" in style or "visibility:hidden" in style or node.get("hidden") is not None:
            return True
        if node.get("aria-hidden") == "true":
            return True
    return {frame.get("width"), frame.get("height")} & {"0", "1"} != set()


def _has_prose(markdown: str) -> bool:
    text = re.sub(r"```.*?```", "", markdown, flags=re.DOTALL)
    return any(line.strip() and not line.startswith("#") for line in text.splitlines())


def _without_asset(markdown: str, path: str, error: Exception) -> str:
    """A picture or video the site no longer serves leaves the text; anything else stops the import."""
    video = f"```reed-video\n{path}\n```"
    if video in markdown:
        return markdown.replace(video, "")
    image = rf"!\[[^\]]*\]\({re.escape(path)}\)"
    if re.search(image, markdown):
        return re.sub(image, "", markdown)
    raise ImportFailure("fetchingAssets", str(error)) from error
