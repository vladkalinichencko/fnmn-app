"""A file sent from the phone, read by its type.

An EPUB keeps its reading order and pictures. An image is its own article.
The phone keeps the original file even when extraction fails.
"""

from __future__ import annotations

from pathlib import Path
from urllib.parse import quote

import pymupdf

from adapters import article, pdf
from adapters.html_markdown import article_markdown
from net.web import Web
from package import Document, ImportFailure, Report, asset_path

TEXT = {".md", ".markdown", ".txt"}
PAGES = {".html", ".htm"}
IMAGES = {".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic", ".heif", ".tif", ".tiff", ".avif"}


def read(name: str, data: bytes, web: Web, report: Report) -> Document:
    suffix = Path(name).suffix.lower()
    if suffix == ".pdf":
        return pdf.transcribe(data, None, None, report)
    if suffix == ".epub":
        return _epub(data)
    if suffix in IMAGES and data:
        path = asset_path(name, suffix)
        return Document(f"![]({path})", Path(name).stem, files={path: data})
    if suffix in TEXT:
        return Document(_text(data), None)
    if suffix in PAGES:
        source = _text(data)
        markdown, assets = article_markdown(source, f"file:///{quote(name)}")
        return article.document(source, markdown, assets, web, report)
    raise ImportFailure("saving", f"the server does not read {suffix or 'these'} files, so the file is kept as it is")


def _epub(data: bytes) -> Document:
    paragraphs: list[str] = []
    files: dict[str, bytes] = {}
    try:
        with pdf.MUPDF_LOCK, pymupdf.open(stream=data, filetype="epub") as book:
            metadata = book.metadata or {}
            for page in book:
                content = page.get_text("dict")
                if not isinstance(content, dict):
                    raise ValueError("missing EPUB page content")
                for block in content["blocks"]:
                    if block["type"] == 1:
                        path = asset_path(f"{page.number}:{block['number']}", "." + block["ext"])
                        files[path] = block["image"]
                        paragraphs.append(f"![]({path})")
                    elif block["type"] == 0:
                        lines = ("".join(span["text"] for span in line["spans"]) for line in block["lines"])
                        paragraphs.append(" ".join(lines).strip())
            if not any(paragraphs):
                raise ValueError("no readable pages")
    except (RuntimeError, ValueError) as error:
        raise ImportFailure("saving", "Could not read this EPUB.", code="epub_failed", detail=str(error)) from error
    return Document("\n\n".join(paragraphs), metadata.get("title"), metadata.get("author"), files)


def _text(data: bytes) -> str:
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ImportFailure("saving", "the file is not UTF-8 text") from error
