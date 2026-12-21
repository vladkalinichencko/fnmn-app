import json

from adapters.conversation import conversation, normalize_copied_math, share_id, turn
from net.web import Web
from package import Document, Report


def read(url: str, web: Web, report: Report) -> Document:
    share = share_id(url, "Grok")
    report("fetchingPage", None, None)
    payload = json.loads(web.text(f"https://grok.com/rest/app-chat/share_links/{share}?useChunk=true"))
    parts = []
    for message in payload.get("responses", []):
        role = message["sender"]
        chunks = message.get("inputChunks" if role == "human" else "outputChunks", [])
        body = "".join(
            text["text"] for chunk in chunks
            if (text := chunk.get("text") or chunk.get("quotedText"))
            and text.get("channel") in (None, "CHANNEL_ASSISTANT_RESPONSE")
        )
        if body.strip():
            parts.append(turn(role, normalize_copied_math(body.strip())))
    return conversation("Grok", payload.get("conversation", {}).get("title"), parts, {})
