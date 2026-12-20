"""A shared chat as the reader's document: the prompt is a quoted plate, the answer plain paragraphs."""

from package import asset_path

_PROMPT = {"user", "human"}


def interactive_page(content: str, files: dict[str, bytes], template: str) -> str:
    whole = content.lstrip()[:15].lower().startswith(("<!doctype", "<html"))
    path = asset_path(content, ".html", "interactive-")
    files[path] = (content if whole else template.replace("{content}", content)).encode()
    return f"```reed-interactive\n{path}\n```"


def turn(role: str, body: str) -> str:
    if role not in _PROMPT:
        return body
    return "\n".join("> " + line if line.strip() else ">" for line in body.split("\n"))
