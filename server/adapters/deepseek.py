import json
import re
from html import escape

from adapters.conversation import chart_page, conversation, interactive_page, normalize_copied_math, share_id, turn
from net.web import Web
from package import Document, Report

_VISUAL = re.compile(r"^```.*?^```[ \t]*$|<BDS:(chart|VISUALIZER)>(.*?)</BDS:\1>", re.MULTILINE | re.DOTALL)
_PREVIEW = """<!doctype html>
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src about:; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:">
<iframe sandbox="allow-scripts" style="border:0;width:100%;height:480px" srcdoc="{content}"></iframe>"""


def _chart(spec: dict, files: dict[str, bytes]) -> str:
    encoding = spec["encoding"]
    x = encoding["x"]
    y = encoding["y"]
    color = encoding.get("color", {}).get("field")
    rows = {}
    series = {}
    for point in spec["data"]["values"]:
        key = point[x["field"]]
        label = str(point[color] if color else y["field"])
        field = series.setdefault(label, str(len(series)))
        rows.setdefault(key, {"x": key})[field] = point[y["field"]]
    mark = spec["mark"]
    title = spec.get("title")
    return chart_page({
        "chartType": mark["type"] if isinstance(mark, dict) else mark,
        "meta": {"title": title.get("text") if isinstance(title, dict) else title},
        "xKey": "x", "xAxisLabel": x.get("title", x["field"]),
        "stacked": y.get("stack") == "zero",
        "series": [{"dataKey": field, "label": label} for label, field in series.items()],
        "data": list(rows.values()),
    }, files)


def read(url: str, web: Web, report: Report) -> Document:
    share = share_id(url, "DeepSeek")
    report("fetchingPage", None, None)
    response = json.loads(web.text(f"https://chat.deepseek.com/api/v0/share/content?share_id={share}"))
    data = response.get("data") or {}
    payload = data.get("biz_data")
    if not payload:
        raise ValueError(data.get("biz_msg") or "DeepSeek share is unavailable")
    parts = []
    files = {}

    def preview(match: re.Match[str]) -> str:
        if not match[1]:
            return match[0]
        if match[1] == "VISUALIZER":
            return interactive_page(escape(match[2]), files, _PREVIEW)
        try:
            chart = _chart(json.loads(match[2]), files)
        except (ValueError, KeyError, TypeError):
            chart = ""
        return chart or f"[Open chart in DeepSeek]({url})"

    for message in payload["messages"]:
        body = "\n\n".join(f["content"] for f in message["fragments"] if f["type"] in {"REQUEST", "RESPONSE"})
        if body.strip():
            body = normalize_copied_math(body)
            if message["role"] == "ASSISTANT":
                body = _VISUAL.sub(preview, body)
            parts.append(turn(message["role"].lower(), body))
    return conversation("DeepSeek", payload.get("title"), parts, files, web)
