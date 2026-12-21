"""Declarative URL classification table: one source of truth for every platform the server knows."""

from __future__ import annotations

from dataclasses import dataclass
from urllib.parse import urlparse


@dataclass(frozen=True)
class SourceSpec:
    kind: str
    name: str
    hosts: tuple[str, ...] = ()
    suffixes: tuple[str, ...] = ()
    importable: bool = True


SPECS: tuple[SourceSpec, ...] = (
    SourceSpec("youtube", "YouTube", hosts=("youtu.be", "youtube.com")),
    SourceSpec("arxiv", "arXiv", hosts=("arxiv.org",)),
    SourceSpec("x", "X", hosts=("x.com", "twitter.com")),
    SourceSpec("substack", "Substack", hosts=("substack.com",)),
    SourceSpec("chatgpt", "ChatGPT", hosts=("chatgpt.com", "chat.openai.com")),
    SourceSpec("claude", "Claude", hosts=("claude.ai",)),
    SourceSpec("deepseek", "DeepSeek", hosts=("chat.deepseek.com",)),
    SourceSpec("gemini", "Gemini", hosts=("gemini.google.com",)),
    SourceSpec("grok", "Grok", hosts=("grok.com",)),
    SourceSpec("pdf", "PDF", suffixes=(".pdf",)),
    SourceSpec("notebook", "Jupyter notebook", suffixes=(".ipynb",), importable=False),
    SourceSpec("web", "Web"),
)

NAMES: dict[str, str] = {spec.kind: spec.name for spec in SPECS}


def _matches_host(host: str, domains: tuple[str, ...]) -> bool:
    return any(host == domain or host.endswith(f".{domain}") for domain in domains)


def source_kind(url: str) -> str | None:
    parsed = urlparse(url)
    if parsed.scheme not in {"http", "https"}:
        return None
    host = (parsed.hostname or "").lower()
    if not host:
        return None
    path = parsed.path.lower()
    for spec in SPECS:
        if spec.hosts and _matches_host(host, spec.hosts):
            return spec.kind
        if spec.suffixes and path.endswith(spec.suffixes):
            return spec.kind
    return "web"
