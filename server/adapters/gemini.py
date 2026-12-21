from lxml import html

from adapters.article import with_assets
from adapters.conversation import conversation, normalize_copied_math, share_id, turn
from adapters.html_markdown import body_markdown
from net.web import Web
from package import Document, Report


def read(url: str, web: Web, report: Report) -> Document:
    share = share_id(url, "Gemini")
    url = f"https://gemini.google.com/share/{share}"
    report("fetchingPage", None, None)
    root = html.fromstring(web.rendered(url))
    parts = []
    assets = {}
    answers = root.xpath('//message-content | //section[@data-test-id="model-response"]')
    if not answers:
        raise ValueError("Gemini share is unavailable")
    for node in root.xpath('//user-query | //*[@data-testid="user-prompt-content"] | $answers', answers=answers):
        if node.tag in ("user-query", "div"):
            prompt = "\n".join(line.text_content() for line in node.iter("p"))
            parts.append(turn("user", prompt.strip()))
            continue
        for button in node.xpath(".//button"):
            button.drop_tree()
        for frame in node.xpath('.//generative-ui-frame | .//iframe[@title="Interactive preview"]'):
            frame.tag = "p"
            frame.clear()
            frame.text = f"[Open interactive preview in Gemini]({url})"
        body, downloads = body_markdown(str(html.tostring(node, encoding="unicode")), url)
        if not body.strip():
            raise ValueError("Gemini response is unavailable")
        parts.append(normalize_copied_math(body))
        assets.update(downloads)
    result = conversation("Gemini", root.xpath("string(//h1)"), parts, {})
    return with_assets(result, assets, web, report)
