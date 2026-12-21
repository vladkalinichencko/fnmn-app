"""A shared chat as the reader's document: the prompt is a quoted plate, the answer plain paragraphs."""

import re
from urllib.parse import urlparse

from package import Document, asset_path

_PROMPT = {"user", "human"}
_WIKI = re.compile(r"\[\[([^\[\]]+)\]\]")
_DISPLAY = re.compile(r"\\\[(.*?)\\\]", re.DOTALL)
_INLINE = re.compile(r"\\\((.+?)\\\)")
_FENCE = re.compile(r"(```[\s\S]*?```)")


def normalize_copied_math(text: str) -> str:
    return "".join(part if part.startswith("```") else _normalize_chunk(part) for part in _FENCE.split(text))


def _normalize_chunk(text: str) -> str:
    text = _WIKI.sub(_wiki_label, text)
    pieces: list[str] = []
    cursor = 0
    for match in _DISPLAY.finditer(text):
        pieces.append(_inline(text[cursor : match.start()]))
        body = match.group(1).strip("\n")
        pieces.append(f"\n\n$$\n{body}\n$$\n\n" if body else "")
        cursor = match.end()
    pieces.append(_inline(text[cursor:]))
    return re.sub(r"\n{3,}", "\n\n", "".join(pieces))


def _wiki_label(match: re.Match[str]) -> str:
    inner = match.group(1)
    if "|" not in inner:
        return match.group(0)
    return inner.split("|", 1)[1]


def _inline(text: str) -> str:
    return _INLINE.sub(lambda match: f"${match.group(1)}$", text)


def share_id(url: str, provider: str) -> str:
    share = re.fullmatch(r"/share/([a-zA-Z0-9_-]+)/?", urlparse(url).path)
    if not share:
        raise ValueError(f"{provider} link is not a public share")
    return share[1]


def conversation(provider: str, title: str | None, parts: list[str], files: dict[str, bytes]) -> Document:
    if not parts:
        raise ValueError(f"{provider} share has no messages")
    title = (title or "").strip() or provider
    return Document(f"# {title}\n\n" + "\n\n".join(parts) + "\n", title, provider, files=files)


def interactive_page(content: str, files: dict[str, bytes], template: str) -> str:
    whole = content.lstrip()[:15].lower().startswith(("<!doctype", "<html"))
    path = asset_path(content, ".html", "interactive-")
    files[path] = (content if whole else template.replace("{content}", content)).encode()
    return f"```reed-interactive\n{path}\n```"


def turn(role: str, body: str) -> str:
    if role not in _PROMPT:
        return body
    return "\n".join("> " + line if line.strip() else ">" for line in body.split("\n"))
