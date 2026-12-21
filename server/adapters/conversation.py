"""A shared chat as the reader's document: the prompt is a quoted plate, the answer plain paragraphs."""

import json
import re
from base64 import b64encode
from pathlib import Path
from urllib.parse import urlparse

from markdown import pipe_table
from net.web import Web
from package import Document, UserIssue, asset_path

_PROMPT = {"user", "human"}
_CHART = Path(__file__).with_name("chart.html").read_text(encoding="utf-8")
_SCRIPTS = {
    re.compile(rb"""(?<=["'])https://cdn\.tailwindcss\.com(?=["'])"""): "https://cdn.tailwindcss.com/3.4.17",
    re.compile(rb"""(?<=["'])https://cdnjs\.cloudflare\.com/ajax/libs/pako/2\.1\.0/pako\.esm\.(?:min\.js|mjs)(?=["'])"""): "https://cdn.jsdelivr.net/npm/pako@2.1.0/dist/pako.esm.mjs",
}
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


def conversation(provider: str, title: str | None, parts: list[str], files: dict[str, bytes], web: Web) -> Document:
    if not parts:
        raise ValueError(f"{provider} share has no messages")
    title = (title or "").strip() or provider
    result = Document(f"# {title}\n\n" + "\n\n".join(parts) + "\n", title, provider, files=files)
    for reference, url in _SCRIPTS.items():
        pages = [name for name, page in files.items() if reference.search(page)]
        if not pages:
            continue
        try:
            script = b"data:text/javascript;base64," + b64encode(web.bytes(url))
        except OSError as error:
            result.warnings += (UserIssue("assets_unavailable", "A widget needs a connection", str(error), "retry_import"),)
            continue
        for name in pages:
            files[name] = reference.sub(script, files[name])
    return result


def interactive_page(content: str, files: dict[str, bytes], template: str) -> str:
    whole = content.lstrip()[:15].lower().startswith(("<!doctype", "<html"))
    path = asset_path(content, ".html", "interactive-")
    files[path] = (content if whole else template.replace("{content}", content)).encode()
    return f"```reed-interactive\n{path}\n```"


def chart_page(chart, files: dict[str, bytes]) -> str:
    if not isinstance(chart, dict):
        return ""
    if not chart.get("data") or not chart.get("series") or not chart.get("xKey"):
        return ""
    if chart.get("chartType") not in ("line", "bar", "scatter"):
        columns = [{"dataKey": chart["xKey"], "label": chart.get("xAxisLabel")}, *chart["series"]]
        rows = [[column.get("label") or column["dataKey"] for column in columns]]
        rows.extend([str(point.get(c["dataKey"], "")) + (c.get("valueSuffix") or "") for c in columns] for point in chart["data"])
        return pipe_table([[value.replace("|", "\\|") for value in row] for row in rows])
    return interactive_page(json.dumps(chart).replace("<", "\\u003c"), files, _CHART)


def turn(role: str, body: str) -> str:
    if role not in _PROMPT:
        return body
    return "\n".join("> " + line if line.strip() else ">" for line in body.split("\n"))
