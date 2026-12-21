import json

from adapters.conversation import conversation, normalize_copied_math, share_id, turn
from net.web import Web
from package import Document, Report


def read(url: str, web: Web, report: Report) -> Document:
    share = share_id(url, "DeepSeek")
    report("fetchingPage", None, None)
    response = json.loads(web.text(f"https://chat.deepseek.com/api/v0/share/content?share_id={share}"))
    data = response.get("data") or {}
    payload = data.get("biz_data")
    if not payload:
        raise ValueError(data.get("biz_msg") or "DeepSeek share is unavailable")
    parts = []
    for message in payload["messages"]:
        body = "\n\n".join(f["content"] for f in message["fragments"] if f["type"] in {"REQUEST", "RESPONSE"})
        if body.strip():
            parts.append(turn(message["role"].lower(), normalize_copied_math(body)))
    return conversation("DeepSeek", payload.get("title"), parts, {})
