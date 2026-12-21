"""Public ChatGPT share conversations.

Tries the clean JSON backend API first (`backend-api/share/<id>`), then the share
page HTML, then headless Chrome if Cloudflare blocks plain HTTP.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

from adapters.conversation import conversation, interactive_page, normalize_copied_math, share_id, turn
from net.errors import DnsError, FetchError
from net.web import Web
from package import Document, ImportFailure, Report

_BACKEND_SHARE = "https://chatgpt.com/backend-api/share/{}"
_ENTITY = re.compile("\ue200([a-z_]+)\ue202(.*?)\ue201", re.DOTALL)
_CHART = Path(__file__).with_name("chart.html").read_text(encoding="utf-8")
_APP_SOURCE = re.compile(r"^App source \(HTML and JavaScript\)\s+```html\n(.*?)\n```$", re.MULTILINE | re.DOTALL)
_APP_PAGE = """<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<script src="https://cdn.tailwindcss.com"></script>
<style>
:root {
  color-scheme: light dark;
  --viz-text: #1c1c1e; --viz-muted: #6c6c70; --viz-border: rgba(60,60,67,.22); --viz-card: rgba(120,120,128,.08);
  --viz-accent: #0a84ff; --viz-accent-bg: rgba(10,132,255,.14);
  --viz-series-1: #0a84ff; --viz-series-2: #30b0c7; --viz-series-3: #ff9f0a; --viz-series-4: #bf5af2;
  --viz-series-5: #30d158; --viz-series-6: #ff453a;
}
@media (prefers-color-scheme: dark) {
  :root {
    --viz-text: #f2f2f7; --viz-muted: #98989f; --viz-border: rgba(235,235,245,.22); --viz-card: rgba(120,120,128,.18);
  }
}
html, body { margin: 0; background: transparent; color: var(--viz-text); font: 16px/1.4 -apple-system, system-ui, sans-serif; }
body { padding: 16px; }
</style>
</head>
<body>
{content}
</body>
</html>
"""


def read(url: str, web: Web, report: Report) -> Document:
    report("fetchingPage", None, None)
    payload = _fetch_conversation(url, share_id(url, "ChatGPT"), web)
    files: dict[str, bytes] = {}
    parts = [text for message in _messages(payload) if (text := _visible(message, files))]
    return conversation("ChatGPT", payload.get("title"), parts, files)


def _fetch_conversation(url: str, share_id: str, web: Web) -> dict:
    errors: list[str] = []
    candidates = (
        ("api", lambda: web.text(_BACKEND_SHARE.format(share_id))),
        ("page", lambda: web.text(url)),
    )
    should_try_browser = False
    for label, fetch in candidates:
        try:
            payload = _conversation(fetch())
        except DnsError as error:
            raise ImportFailure("fetchingPage", str(error)) from error
        except OSError as error:
            errors.append(f"{label}: {error}")
            if not isinstance(error, FetchError) or error.may_need_browser:
                should_try_browser = True
            continue
        if payload is not None:
            return payload
    if should_try_browser:
        try:
            payload = _conversation(web.rendered(url))
        except OSError as error:
            errors.append(f"Chrome: {error}")
        else:
            if payload is not None:
                return payload
    reason = "; ".join(errors) if errors else "ChatGPT did not return the conversation"
    if errors:
        raise ImportFailure("fetchingPage", reason)
    raise ValueError(reason)


def _conversation(raw: str) -> dict | None:
    stripped = raw.lstrip()
    if stripped.startswith(("{", "[")):
        try:
            parsed = json.loads(raw)
        except json.JSONDecodeError:
            parsed = None
        if isinstance(parsed, dict) and (parsed.get("linear_conversation") or parsed.get("mapping")):
            return parsed
    values = _enqueue_values(raw)
    if values is None:
        return None
    data = _share_data(_hydrate(values))
    if isinstance(data, dict) and (data.get("linear_conversation") or data.get("mapping")):
        return data
    return None


def _messages(payload: dict) -> list:
    linear = payload.get("linear_conversation")
    if isinstance(linear, list) and linear:
        return [item.get("message") or item for item in linear if isinstance(item, dict)]
    mapping = payload.get("mapping") or {}
    current = payload.get("current_node")
    chain = []
    seen: set[str] = set()
    while isinstance(current, str) and current not in seen and current in mapping:
        seen.add(current)
        node = mapping[current] or {}
        chain.append(node.get("message"))
        current = node.get("parent")
    chain.reverse()
    return [message for message in chain if message]


def _visible(message, files: dict[str, bytes]) -> str | None:
    if not isinstance(message, dict):
        return None
    author = ((message.get("author") or {}).get("role") or "").strip()
    if author in {"system", "tool"}:
        return None
    metadata = message.get("metadata") or {}
    if metadata.get("is_visually_hidden_from_conversation"):
        return None
    content = message.get("content") or {}
    if content.get("content_type") == "genui":
        return _app(content, files)
    if content.get("content_type") not in {None, "text", "multimodal_text"}:
        return None
    text = (metadata.get("model_dil_v2") or {}).get("fallbackMarkdown")
    if not text:
        texts = (part.strip() if isinstance(part, str) else _app(part, files) for part in content.get("parts") or [])
        text = "\n\n".join(filter(None, texts))
    text = _entities(text, files)
    if any(block["type"] == "app_block" for block in metadata.get("genui_components") or []):
        text = _APP_SOURCE.sub(lambda match: interactive_page(match[1], files, _APP_PAGE), text)
    body = normalize_copied_math(text).strip()
    if not body:
        return None
    return turn(author, body)


def _entities(text: str, files: dict[str, bytes]) -> str:
    """ChatGPT marks what its own interface draws with private-use brackets: `\\ue200 kind \\ue202 json \\ue201`.
    A generated app becomes a figure that the reader opens as a page, an entity keeps its name, and citations,
    reactions and image galleries, which cannot be shown, go."""

    def replace(match: re.Match[str]) -> str:
        kind, payload = match.groups()
        if kind == "genui":
            try:
                page = _app(json.loads(payload), files)
            except json.JSONDecodeError:
                return ""
            return f"\n\n{page}\n\n" if page else ""
        if kind == "entity":
            return _entity_name(payload)
        if kind == "url":
            label, _, url = payload.partition("\ue202")
            return f"[{label}]({url})" if url.startswith(("https://", "http://")) else label
        return ""

    return _ENTITY.sub(replace, text)


def _entity_name(payload: str) -> str:
    try:
        value = json.loads(payload)
    except json.JSONDecodeError:
        return ""
    return str(value[1]) if isinstance(value, list) and len(value) > 1 else ""


def _app(payload: object, files: dict[str, bytes]) -> str:
    if not isinstance(payload, dict):
        return ""
    widget = payload.get("charts_widget_v2")
    if isinstance(widget, dict):
        return _chart(widget.get("content"), files)
    block = payload.get("app_block")
    if not isinstance(block, dict):
        return ""
    content = block.get("content")
    if block.get("language") not in ("html", "svg") or not isinstance(content, str) or not content.strip():
        return ""
    return interactive_page(content, files, _APP_PAGE)


def _chart(chart, files: dict[str, bytes]) -> str:
    if not isinstance(chart, dict) or chart.get("chartType") not in ("line", "bar", "scatter"):
        return ""
    if not chart.get("data") or not chart.get("series") or not chart.get("xKey"):
        return ""
    return interactive_page(json.dumps(chart).replace("<", "\\u003c"), files, _CHART)


def _enqueue_values(raw: str) -> list | None:
    key = "streamController.enqueue("
    start = raw.find(key)
    if start < 0:
        return None
    opening = start + len(key)
    if opening >= len(raw) or raw[opening] != '"':
        return None
    cursor = opening + 1
    while cursor < len(raw):
        if raw[cursor] == "\\":
            cursor += 2
            continue
        if raw[cursor] == '"':
            break
        cursor += 1
    try:
        encoded = json.loads(raw[opening : cursor + 1])
        values = json.loads(encoded)
    except (json.JSONDecodeError, TypeError):
        return None
    return values if isinstance(values, list) else None


def _hydrate(values: list):
    hydrated: dict[int, object] = {}

    def walk(index: int):
        if index < 0 or index >= len(values):
            return None
        if index in hydrated:
            return hydrated[index]
        value = values[index]
        if isinstance(value, list):
            out: list = []
            hydrated[index] = out
            out.extend(walk(item) if isinstance(item, int) else item for item in value)
            return out
        if isinstance(value, dict):
            out_dict: dict = {}
            hydrated[index] = out_dict
            for raw_key, raw_val in value.items():
                if isinstance(raw_key, str) and raw_key.startswith("_") and raw_key[1:].lstrip("-").isdigit():
                    real_key = walk(int(raw_key[1:]))
                else:
                    real_key = raw_key
                if not isinstance(real_key, str):
                    continue
                out_dict[real_key] = walk(raw_val) if isinstance(raw_val, int) else raw_val
            return out_dict
        hydrated[index] = value
        return value

    return walk(0)


def _share_data(root) -> dict | None:
    if not isinstance(root, dict):
        return None
    loader = root.get("loaderData")
    if isinstance(loader, dict):
        for key, value in loader.items():
            if "share" not in key or not isinstance(value, dict):
                continue
            server = value.get("serverResponse")
            data = server.get("data") if isinstance(server, dict) else None
            if isinstance(data, dict):
                return data
    return root
