"""Single binding from each source kind in `sources.SPECS` to its adapter reader."""

from __future__ import annotations

from collections.abc import Callable

from adapters import article, arxiv, chatgpt, claude, deepseek, gemini, grok, pdf, x, youtube
from net.web import Web
from package import Document, Hub, Report, Video

AdapterReader = Callable[[str, Web, Report], Document | Video | Hub]

ADAPTERS: dict[str, AdapterReader] = {
    "web": article.read,
    "substack": article.read,
    "arxiv": arxiv.read,
    "pdf": pdf.read,
    "x": x.read,
    "chatgpt": chatgpt.read,
    "claude": claude.read,
    "deepseek": deepseek.read,
    "gemini": gemini.read,
    "grok": grok.read,
    "youtube": youtube.read,
}
