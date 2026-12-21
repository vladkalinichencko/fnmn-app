import json
import re

from adapters.conversation import chart_page, conversation, normalize_copied_math, share_id, turn
from net.web import Web
from package import Document, Report

_CARD = re.compile(r'<grok:render card_id="([^"]+)"[^>]*>.*?</grok:render>', re.DOTALL)


def _chart(config: dict, files: dict[str, bytes]) -> str:
    data = config.get("data", {})
    rows = [{"x": label} for label in data.get("labels", [])]
    series = []
    for index, dataset in enumerate(data.get("datasets", [])):
        key = str(index)
        series.append({"dataKey": key, "label": dataset.get("label"), "color": dataset.get("borderColor")})
        for row, value in zip(rows, dataset["data"], strict=False):
            row[key] = value
    axis = config.get("options", {}).get("scales", {}).get("y", {})
    return chart_page({
        "chartType": config.get("type"), "xKey": "x", "data": rows, "series": series,
        "yAxisMin": axis.get("min"), "yAxisMax": axis.get("max"),
    }, files)


def read(url: str, web: Web, report: Report) -> Document:
    share = share_id(url, "Grok")
    report("fetchingPage", None, None)
    payload = json.loads(web.text(f"https://grok.com/rest/app-chat/share_links/{share}"))
    parts = []
    files = {}
    for message in payload.get("responses", []):
        body = message["message"].strip()
        if message["sender"] == "assistant":
            cards = {card["id"]: card for card in map(json.loads, message.get("cardAttachmentsJson", []))}
            body = _CARD.sub(lambda match, cards=cards: _render(cards.get(match[1], {}), url, files), body)
        if body:
            parts.append(turn(message["sender"], normalize_copied_math(body)))
    return conversation("Grok", payload.get("conversation", {}).get("title"), parts, files, web)


def _render(card: dict, url: str, files: dict[str, bytes]) -> str:
    if card.get("cardType") == "chart_card":
        try:
            page = _chart(json.loads(card.get("config") or "{}"), files)
        except json.JSONDecodeError:
            page = ""
        return f"\n\n{page}\n\n" if page else f"[Open chart in Grok]({url})"
    source = card.get("url")
    return f" [Source]({source})" if source else f" [Open in Grok]({url})"
