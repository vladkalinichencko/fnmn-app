"""X posts, threads, articles, and shared X parsing primitives.

Every read starts with the public syndication payload: the post's text, author, photos,
video, quoted post, and ancestors. Thread continuations and long-form articles read
through `web.browser("x")`, never importing Chrome or httpx directly. `digest/x.py`
reuses `HOME`, `SYNDICATION`, `fetch_tweet`, `permalink`, `expand_urls`, and
`best_video_stream` from here so X parsing rules live in one place.
"""

from __future__ import annotations

import json
import re
from urllib.parse import urlparse

from lxml import html

from net.web import Web
from package import Document, Hub, ImportFailure, Report, UserIssue, asset_path
from sources import source_kind

SYNDICATION = "https://cdn.syndication.twimg.com/tweet-result"
FXTWITTER = "https://api.fxtwitter.com/i/status"
HOME = "https://x.com"
_STATUS = re.compile(r"/status(?:es)?/(\d+)")
_ARTICLE = re.compile(r"/i/article/(\d+)")
_RAW_URL = re.compile(r"(?<!\]\()https?://[^\s<>()\"'\]]+", re.IGNORECASE)
_TRAILING_LINK = re.compile(r"(?:\s*https://t\.co/\w+)+\s*$")
_RESERVED_PATHS = {"home", "explore", "notifications", "messages", "search", "settings", "compose", "i", "login", "intent", "share"}
_HANDLE = re.compile(r"^[A-Za-z0-9_]{1,30}$")
THREAD_LIMIT = 25


def _normalize_tweet(payload: object) -> dict | None:
    if not isinstance(payload, dict):
        return None
    if payload.get("__typename") == "Tweet":
        return payload
    tweet = payload.get("tweet")
    if isinstance(tweet, dict) and tweet.get("id"):
        return _from_fxtwitter(tweet)
    return None


def _from_fxtwitter(tweet: dict) -> dict:
    raw = tweet.get("raw_text") or {}
    author = tweet.get("author") or {}
    urls = [
        {
            "url": facet.get("original") or "",
            "expanded_url": facet.get("replacement") or facet.get("original") or "",
        }
        for facet in (raw.get("facets") or [])
        if facet.get("type") == "url" and facet.get("original")
    ]
    article = tweet.get("article")
    if isinstance(article, dict) and article.get("id"):
        urls.append({"url": "", "expanded_url": f"{HOME}/i/article/{article['id']}"})
    media_details = []
    for item in ((tweet.get("media") or {}).get("all") or []):
        kind = item.get("type")
        if kind == "photo" and item.get("url"):
            media_details.append({"type": "photo", "media_url_https": item["url"].split("?", 1)[0]})
        elif kind in ("video", "gif"):
            variants = []
            for fmt in item.get("formats") or []:
                container = fmt.get("container")
                content_type = "application/x-mpegURL" if container == "m3u8" else "video/mp4" if container == "mp4" else ""
                if content_type and fmt.get("url"):
                    variants.append({"content_type": content_type, "url": fmt["url"], "bitrate": fmt.get("bitrate") or 0})
            if not variants and item.get("url"):
                variants.append({"content_type": "video/mp4", "url": item["url"], "bitrate": 0})
            media_details.append(
                {
                    "type": "animated_gif" if kind == "gif" else "video",
                    "media_url_https": item.get("thumbnail_url"),
                    "expanded_url": tweet.get("url"),
                    "video_info": {"variants": variants},
                }
            )
    result = {
        "__typename": "Tweet",
        "id_str": str(tweet["id"]),
        "text": raw.get("text") or tweet.get("text") or "",
        "created_at": tweet.get("created_at"),
        "user": {"name": author.get("name") or "", "screen_name": author.get("screen_name") or ""},
        "entities": {"urls": urls},
        "mediaDetails": media_details,
    }
    if isinstance(tweet.get("quote"), dict) and tweet["quote"].get("id"):
        result["quoted_tweet"] = _from_fxtwitter(tweet["quote"])
    return result


def fetch_tweet(web: Web, status_id: str) -> dict | None:
    payload = json.loads(web.text(f"{FXTWITTER}/{status_id}"))
    return _normalize_tweet(payload)


def permalink(post: dict) -> str:
    handle = (post.get("user") or {}).get("screen_name") or "x"
    return f"{HOME}/{handle}/status/{post['id_str']}"


def _is_article_url(url: str) -> bool:
    return source_kind(url) == "x" and _ARTICLE.search(urlparse(url).path) is not None


def strip_article_urls(text: str) -> str:
    cleaned = _RAW_URL.sub(lambda match: "" if _is_article_url(match.group(0)) else match.group(0), text)
    if cleaned == text:
        return text
    cleaned = re.sub(r"[ \t]{2,}", " ", cleaned)
    cleaned = re.sub(r"[ \t]+\n", "\n", cleaned)
    cleaned = re.sub(r"\n[ \t]+", "\n", cleaned)
    cleaned = re.sub(r"\n{3,}", "\n\n", cleaned)
    return cleaned.strip()


def expand_urls(text: str, post: dict) -> str:
    for entity in (post.get("entities") or {}).get("urls") or []:
        raw_url = entity.get("url") or ""
        if not raw_url:
            continue
        text = text.replace(raw_url, entity.get("expanded_url") or raw_url)
    return strip_article_urls(_TRAILING_LINK.sub("", text).strip())


def plain_text(post: dict) -> str:
    return expand_urls(post.get("text") or "", post)


def best_video_stream(item: dict) -> str | None:
    """The playable address the syndication payload carries: adaptive HLS first, then the largest mp4."""
    variants = ((item.get("video_info") or {}).get("variants")) or []
    hls = next(
        (v.get("url") for v in variants if v.get("content_type") == "application/x-mpegURL" and v.get("url")),
        None,
    )
    if hls:
        return hls
    mp4s = [v for v in variants if v.get("content_type") == "video/mp4" and v.get("url")]
    return max(mp4s, key=lambda v: v.get("bitrate") or 0).get("url") if mp4s else None


def _profile_handle(path: str) -> str | None:
    parts = [part for part in path.split("/") if part]
    if len(parts) != 1:
        return None
    candidate = parts[0]
    if candidate.lower() in _RESERVED_PATHS or not _HANDLE.match(candidate):
        return None
    return candidate


def read(url: str, web: Web, report: Report) -> Document | Hub:
    report("fetchingPage", None, None)
    path = urlparse(url).path
    if _ARTICLE.search(path):
        return _article(url, web, report)
    match = _STATUS.search(path)
    if match is None:
        handle = _profile_handle(path)
        if handle is not None:
            profile_url = f"{HOME}/{handle}"
            return Hub(title=f"@{handle}", url=profile_url, author=f"@{handle}", publisher={"name": f"@{handle}", "homepage": profile_url})
        raise ValueError("X link is not a single post")
    post = fetch_tweet(web, match.group(1))
    if post is None:
        raise ImportFailure("fetchingPage", "X did not return the post", code="x_post_unavailable", detail=url)
    article = _article_link(post)
    if article is not None:
        return _article(article, web, report)
    return _thread(post, web, report)


def _article_urls(post: dict) -> list[str]:
    found: list[str] = []
    seen: set[str] = set()
    for entity in (post.get("entities") or {}).get("urls") or []:
        expanded = entity.get("expanded_url") or ""
        if expanded and _is_article_url(expanded) and expanded not in seen:
            seen.add(expanded)
            found.append(expanded)
    for match in _RAW_URL.finditer(post.get("text") or ""):
        candidate = match.group(0).rstrip(".,;:!?")
        if _is_article_url(candidate) and candidate not in seen:
            seen.add(candidate)
            found.append(candidate)
    return found


def _article_link(post: dict) -> str | None:
    """A post that is only an article card: its whole content is an https://x.com/i/article/… link."""
    article_urls = _article_urls(post)
    if not article_urls:
        return None
    if not plain_text(post).strip(" 🧵"):
        return article_urls[0]
    return None


def _article(url: str, web: Web, report: Report) -> Document:
    """A long-form article renders only for the logged-in reader; its body is the article view's draft blocks."""
    try:
        with web.browser("x") as tab:
            markup = tab.render(url)
            title, author, paragraphs, images = _article_parts(markup)
            document = Document("", title, author)
            lines = list(paragraphs)
            for index, source in enumerate(images):
                report("fetchingAssets", index + 1, len(images))
                path = _image(document, source, index, tab.fetch)
                if path:
                    lines.append(f"![{index + 1}]({path})")
    except OSError as error:
        raise ValueError(f"the article needs the reader browser: {error}") from error
    document.markdown = "# " + title + "\n\n" + "\n\n".join(lines) + "\n"
    return document


def _image(document: Document, source: str, index: int, fetch) -> str | None:
    path = asset_path(source, f"-{index}.jpg")
    if path not in document.files:
        try:
            document.files[path] = fetch(source)
        except (OSError, ValueError) as error:
            document.warnings += (UserIssue("x_media_unavailable", "An image could not be loaded", f"{source}: {error}"),)
            return None
    return path


def _article_parts(markup: str) -> tuple[str, str | None, list[str], list[str]]:
    document = html.fromstring(markup)
    views = document.xpath('//div[@data-testid="twitterArticleRichTextView"]')
    if not views:
        raise ValueError("the article did not render; is the x profile logged in?")
    view = views[0]
    header = [child for child in view.getparent() if child is not view]
    title = header[0].text_content().strip() if header else "X article"
    byline = header[1].text_content().strip() if len(header) > 1 else ""
    author = byline.split("@")[0].strip(" ·") or None
    blocks = view.xpath('.//div[contains(@class,"public-DraftStyleDefault-block")]')
    paragraphs = [strip_article_urls(block.text_content()) for block in blocks]
    images = [src for src in view.xpath('.//img[contains(@src,"/media/")]/@src')]
    return title, author, [p for p in paragraphs if p], images


def _thread(post: dict, web: Web, report: Report) -> Document:
    """The post and ancestors come from syndication; continuations below come from `web.browser('x')`."""
    user = post.get("user") or {}
    handle = (user.get("screen_name") or "").strip()
    author = (user.get("name") or "").strip()
    name = author or "X"
    document = Document("", name, author or None)
    ancestors = _ancestors(post)
    messages = [plain_text(ancestor) for ancestor in ancestors]
    messages.append(_message_markdown(post, web, document, report))
    quoted = post.get("quoted_tweet")
    if quoted:
        quoted_text = plain_text(quoted)
        if quoted_text:
            messages.append(f"> {quoted_text}")
    messages += _read_continuation(post, handle, web, document)
    root = ancestors[0] if ancestors else post
    body = "# " + name + "\n\n" + "\n\n".join(part for part in messages if part)
    for article_url in _article_urls(post):
        body += f"\n\n[article on X]({article_url})"
    body += f"\n\n[thread on X]({permalink(root)})\n"
    document.markdown = body
    return document


def _read_continuation(post: dict, handle: str, web: Web, document: Document) -> list[str]:
    try:
        with web.browser("x") as tab:
            tab.goto(permalink(post))
            tab.crawl(4)
            return _continuations(tab.html(), handle, post["id_str"], tab.fetch, document)
    except OSError as error:
        document.warnings += (UserIssue("x_thread_unverified", "Could not check the rest of the thread", str(error)),)
        return []


def _ancestors(post: dict) -> list[dict]:
    """The messages above the post, root first; `parent` rides inside each syndication payload."""
    messages: list[dict] = []
    current = post
    while len(messages) < THREAD_LIMIT:
        parent = current.get("parent")
        if not isinstance(parent, dict) or not parent.get("id_str"):
            break
        messages.insert(0, parent)
        current = parent
    return messages


def _continuations(markup: str, handle: str, focal_id: str, fetch, document: Document) -> list[str]:
    """The author's own messages in the conversation, the thread going on below the linked post."""
    sections: list[str] = []
    if not handle:
        return sections
    for message in _conversation(markup):
        if message["handle"].lower() != handle.lower() or message["id"] == focal_id or not message["text"]:
            continue
        parts = [message["text"]]
        for index, source in enumerate(message["images"][:4]):
            path = _image(document, source, index, fetch)
            if path:
                parts.append(f"![{index + 1}]({path})")
        sections.append("\n\n".join(parts))
        if len(sections) >= THREAD_LIMIT:
            break
    return sections


def _conversation(markup: str) -> list[dict]:
    """Every tweet the page renders, in the order it shows them."""
    document = html.fromstring(markup)
    messages = []
    for article in document.xpath('//article[@data-testid="tweet"]'):
        hrefs = [h for h in article.xpath('.//a[contains(@href,"/status/")]/@href') if "/analytics" not in h]
        match = re.search(r"/([A-Za-z0-9_]+)/status(?:es)?/(\d+)", hrefs[0]) if hrefs else None
        if match is None:
            continue
        texts = article.xpath('.//div[@data-testid="tweetText"]')
        messages.append({
            "handle": match.group(1),
            "id": match.group(2),
            "text": strip_article_urls(texts[0].text_content()) if texts else None,
            "images": [src for src in article.xpath('.//img[contains(@src,"/media/")]/@src')],
        })
    return messages


def _message_markdown(post: dict, web: Web, document: Document, report: Report) -> str:
    parts = [plain_text(post)]
    index = 0
    for item in post.get("mediaDetails") or []:
        if item.get("type") == "photo":
            source = item.get("media_url_https")
            if not source:
                continue
            report("fetchingAssets", len(document.files), None)
            path = _image(document, source, index, lambda url: web.bytes(f"{url}?name=large"))
            index += 1
            if path:
                parts.append(f"![{index}]({path})")
        elif item.get("type") in ("video", "animated_gif"):
            poster_path = None
            poster = item.get("media_url_https")
            if poster:
                report("fetchingAssets", len(document.files), None)
                poster_path = _image(document, poster, index, web.bytes)
                index += 1
            stream = best_video_stream(item)
            if stream:
                lines = f"{stream}\n{poster_path}" if poster_path else stream
                parts.append(f"```reed-video\n{lines}\n```")
            else:
                if poster_path:
                    parts.append(f"![{index}]({poster_path})")
                if item.get("expanded_url"):
                    parts.append(f"[video]({item['expanded_url']})")
    return "\n\n".join(part for part in parts if part)
