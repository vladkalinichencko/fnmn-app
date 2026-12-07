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
from package import Document, Hub, Report, asset_path

SYNDICATION = "https://cdn.syndication.twimg.com/tweet-result"
HOME = "https://x.com"
_STATUS = re.compile(r"/status(?:es)?/(\d+)")
_ARTICLE = re.compile(r"/i/article/(\d+)")
_TRAILING_LINK = re.compile(r"(?:\s*https://t\.co/\w+)+\s*$")
_RESERVED_PATHS = {"home", "explore", "notifications", "messages", "search", "settings", "compose", "i", "login", "intent", "share"}
_HANDLE = re.compile(r"^[A-Za-z0-9_]{1,30}$")
THREAD_LIMIT = 25


def fetch_tweet(web: Web, status_id: str) -> dict | None:
    payload = json.loads(web.text(f"{SYNDICATION}?id={status_id}&token=a&lang=en"))
    return payload if isinstance(payload, dict) and payload.get("__typename") == "Tweet" else None


def permalink(post: dict) -> str:
    handle = (post.get("user") or {}).get("screen_name") or "x"
    return f"{HOME}/{handle}/status/{post['id_str']}"


def expand_urls(text: str, post: dict) -> str:
    for entity in (post.get("entities") or {}).get("urls") or []:
        text = text.replace(entity.get("url") or "", entity.get("expanded_url") or entity.get("url") or "")
    return _TRAILING_LINK.sub("", text).strip()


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
        raise ValueError("X did not return the post")
    article = _article_link(post)
    if article is not None:
        return _article(article, web, report)
    return _thread(post, web, report)


def _article_link(post: dict) -> str | None:
    """A post that is only an article card: its whole content is an https://x.com/i/article/… link."""
    for entity in (post.get("entities") or {}).get("urls") or []:
        expanded = entity.get("expanded_url") or ""
        if _ARTICLE.search(urlparse(expanded).path):
            remainder = plain_text(post).replace(expanded, "").replace(entity.get("url") or "", "").strip(" 🧵")
            if not remainder:
                return expanded
    return None


def _article(url: str, web: Web, report: Report) -> Document:
    """A long-form article renders only for the logged-in reader; its body is the article view's draft blocks."""
    try:
        with web.browser("x") as tab:
            markup = tab.render(url)
            title, author, paragraphs, images = _article_parts(markup)
            files: dict[str, bytes] = {}
            lines = list(paragraphs)
            for index, source in enumerate(images):
                report("fetchingAssets", index + 1, len(images))
                path = asset_path(source, f"-{index}.jpg")
                try:
                    files[path] = tab.fetch(source)
                except (OSError, ValueError):
                    continue
                lines.append(f"![{index + 1}]({path})")
    except OSError as error:
        raise ValueError(f"the article needs the reader browser: {error}") from error
    return Document("# " + title + "\n\n" + "\n\n".join(lines) + "\n", title, author, files=files)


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
    paragraphs = [block.text_content().strip() for block in blocks]
    images = [src for src in view.xpath('.//img[contains(@src,"/media/")]/@src')]
    return title, author, [p for p in paragraphs if p], images


def _thread(post: dict, web: Web, report: Report) -> Document:
    """The post and ancestors come from syndication; continuations below come from `web.browser('x')`."""
    files: dict[str, bytes] = {}
    user = post.get("user") or {}
    handle = (user.get("screen_name") or "").strip()
    name = (user.get("name") or "").strip() or "X"
    ancestors = _ancestors(post)
    messages = [plain_text(ancestor) for ancestor in ancestors]
    messages.append(_message_markdown(post, web, files, report))
    quoted = post.get("quoted_tweet")
    if quoted:
        messages.append(f"> {plain_text(quoted)}")
    continuation, media = _read_continuation(post, handle, web)
    messages += continuation
    files.update(media)
    root = ancestors[0] if ancestors else post
    body = "# " + name + "\n\n" + "\n\n".join(part for part in messages if part)
    body += f"\n\n[thread on X]({permalink(root)})\n"
    return Document(body, name, (user.get("name") or "").strip() or None, files=files)


def _read_continuation(post: dict, handle: str, web: Web) -> tuple[list[str], dict[str, bytes]]:
    try:
        with web.browser("x") as tab:
            tab.goto(permalink(post))
            tab.crawl(4)
            return _continuations(tab.html(), handle, post["id_str"], tab.fetch)
    except OSError:
        return [], {}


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


def _continuations(markup: str, handle: str, focal_id: str, fetch) -> tuple[list[str], dict[str, bytes]]:
    """The author's own messages in the conversation, the thread going on below the linked post."""
    sections: list[str] = []
    files: dict[str, bytes] = {}
    if not handle:
        return sections, files
    for message in _conversation(markup):
        if message["handle"].lower() != handle.lower() or message["id"] == focal_id or not message["text"]:
            continue
        parts = [message["text"]]
        for index, source in enumerate(message["images"][:4]):
            path = asset_path(source, f"-{index}.jpg")
            if path in files:
                parts.append(f"![{index + 1}]({path})")
                continue
            try:
                files[path] = fetch(source)
            except (OSError, ValueError):
                continue
            parts.append(f"![{index + 1}]({path})")
        sections.append("\n\n".join(parts))
        if len(sections) >= THREAD_LIMIT:
            break
    return sections, files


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
            "text": texts[0].text_content().strip() if texts else None,
            "images": [src for src in article.xpath('.//img[contains(@src,"/media/")]/@src')],
        })
    return messages


def _message_markdown(post: dict, web: Web, files: dict[str, bytes], report: Report) -> str:
    parts = [plain_text(post)]
    index = 0
    for item in post.get("mediaDetails") or []:
        if item.get("type") == "photo":
            source = item.get("media_url_https")
            if not source:
                continue
            path = asset_path(source, f"-{index}.jpg")
            index += 1
            if path not in files:
                report("fetchingAssets", len(files), None)
                try:
                    files[path] = web.bytes(f"{source}?name=large")
                except (OSError, ValueError):
                    continue
            parts.append(f"![{index}]({path})")
        elif item.get("type") in ("video", "animated_gif"):
            poster_path = None
            poster = item.get("media_url_https")
            if poster:
                path = asset_path(poster, f"-{index}.jpg")
                index += 1
                if path not in files:
                    report("fetchingAssets", len(files), None)
                    try:
                        files[path] = web.bytes(poster)
                    except (OSError, ValueError):
                        poster = None
                if path in files:
                    poster_path = path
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
