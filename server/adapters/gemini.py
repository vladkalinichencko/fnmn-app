import json

from lxml import html

from adapters.article import with_assets
from adapters.conversation import conversation, interactive_page, normalize_copied_math, share_id, turn
from adapters.html_markdown import body_markdown
from net.errors import BrowserError
from net.web import Web
from package import Document, Report

_SHARE_DATA = "https://gemini.google.com/_/BardChatUi/data/batchexecute?rpcids=ujx1Bf"
_FRAMES = './/generative-ui-frame | .//iframe[@title="Interactive preview" and not(ancestor::generative-ui-frame)]'


def _preloaded(root) -> dict[int, str]:
    for script in root.xpath('//script[@data-bg3-relay-preload]/text()'):
        for event in json.loads(script).get("events", []):
            if event.get("id") == "sharedConversation:0" and event.get("kind") == "chunk":
                chunk, _ = json.JSONDecoder().raw_decode(event["chunk"], 1)
                shared = chunk["data"]["viewer"]["rpcs"]["getSharedConversation"]["sharedConversation"]
                turns = shared["content"]["conversation"]["turns"]
                return {
                    index: child["assistedUiContent"]["htmlCode"]
                    for index, entry in enumerate(turns)
                    for child in entry["response"]["selectedParsedResponse"]["constrainedChildren"]
                    if child.get("assistedUiContent")
                }
    return {}


def _widgets(raw: str) -> dict[int, str]:
    widgets = {}
    for line in raw.splitlines():
        if not line.startswith("[["):
            continue
        for row in json.loads(line):
            if row[:2] != ["wrb.fr", "ujx1Bf"]:
                continue
            for index, entry in enumerate(json.loads(row[2])[0][1]):
                answer = entry[3][0][0]
                if len(answer) > 42 and answer[42]:
                    widgets[index] = answer[42][0]
    return widgets


def read(url: str, web: Web, report: Report) -> Document:
    share = share_id(url, "Gemini")
    url = f"https://gemini.google.com/share/{share}"
    report("fetchingPage", None, None)
    widgets = {}
    with web.browser("web") as tab:
        root = html.fromstring(tab.render(url))
        if root.xpath(_FRAMES):
            try:
                widgets = _preloaded(root) or _widgets(tab.response_text(_SHARE_DATA))
            except (BrowserError, ValueError, IndexError, TypeError, KeyError):
                widgets = {}
    files = {}
    parts = []
    assets = {}
    answers = root.xpath('//message-content | //section[@data-test-id="model-response"]')
    if not answers:
        raise ValueError("Gemini share is unavailable")
    for index, node in enumerate(answers):
        for frame in node.xpath(_FRAMES):
            frame.tag = "p"
            frame.clear()
            if index in widgets:
                page = html.fromstring(widgets[index])
                for script in page.xpath('//script[starts-with(@class,"injected-")]'):
                    script.drop_tree()
                frame.text = interactive_page(str(html.tostring(page, encoding="unicode")), files, "{content}")
            else:
                frame.text = f"[Open interactive preview in Gemini]({url})"
    for node in root.xpath('//user-query | //*[@data-testid="user-prompt-content"] | $answers', answers=answers):
        if node.tag in ("user-query", "div"):
            prompt = "\n".join(line.text_content() for line in node.iter("p"))
            parts.append(turn("user", prompt.strip()))
            continue
        for button in node.xpath(".//button"):
            button.drop_tree()
        body, downloads = body_markdown(str(html.tostring(node, encoding="unicode")), url)
        if not body.strip():
            raise ValueError("Gemini response is unavailable")
        parts.append(normalize_copied_math(body))
        assets.update(downloads)
    result = conversation("Gemini", root.xpath("string(//h1)"), parts, files, web)
    return with_assets(result, assets, web, report)
