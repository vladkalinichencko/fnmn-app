"""A file sent from the phone, read by its type.

An EPUB keeps its reading order, chapters, formatting, cover, and pictures.
An image is its own article. The phone keeps the original file even when extraction fails.
"""

from __future__ import annotations

import html as html_lib
import io
import posixpath
import re
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path
from urllib.parse import quote, unquote, urlparse

from adapters import article, pdf
from adapters.html_markdown import article_markdown, body_markdown
from markdown import normalize
from net.web import Web
from package import Document, ImportFailure, Report, asset_path

TEXT = {".md", ".markdown", ".txt"}
PAGES = {".html", ".htm"}
IMAGES = {".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic", ".heif", ".tif", ".tiff", ".avif"}
_EPUB_ORIGIN = "https://epub.local/"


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


def _local(tag: str) -> str:
    return tag.rsplit("}", 1)[-1].lower()


def _resolve_zip_path(base_dir: str, href: str) -> str:
    clean_href = unquote(href.split("#", 1)[0].split("?", 1)[0])
    joined = posixpath.join(base_dir, clean_href) if base_dir else clean_href
    return posixpath.normpath(joined).lstrip("/")


def _epub_opf_path(archive: zipfile.ZipFile) -> str:
    if "META-INF/container.xml" in archive.namelist():
        root = ET.fromstring(archive.read("META-INF/container.xml"))
        for elem in root.iter():
            if _local(elem.tag) == "rootfile":
                full_path = elem.attrib.get("full-path")
                if full_path:
                    return full_path.lstrip("/")
    for name in archive.namelist():
        if name.lower().endswith(".opf"):
            return name
    raise ValueError("missing OPF package descriptor")


def _epub(data: bytes) -> Document:
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            names_lower = {name.lower(): name for name in archive.namelist()}
            opf_path = _epub_opf_path(archive)
            opf_entry = names_lower.get(opf_path.lower())
            if not opf_entry:
                raise ValueError(f"missing OPF entry: {opf_path}")
            opf_dir = posixpath.dirname(opf_entry)
            package_root = ET.fromstring(archive.read(opf_entry))

            title: str | None = None
            authors: list[str] = []
            cover_id: str | None = None
            manifest: dict[str, tuple[str, str, set[str]]] = {}
            spine_ids: list[str] = []

            for elem in package_root.iter():
                tag = _local(elem.tag)
                if tag == "title" and title is None and elem.text and elem.text.strip():
                    title = html_lib.unescape(elem.text.strip())
                elif tag == "creator" and elem.text and elem.text.strip():
                    author_name = html_lib.unescape(elem.text.strip())
                    if author_name not in authors:
                        authors.append(author_name)
                elif tag == "meta" and elem.attrib.get("name", "").lower() == "cover":
                    cover_id = elem.attrib.get("content")
                elif tag == "item":
                    item_id = elem.attrib.get("id")
                    href = elem.attrib.get("href")
                    if item_id and href:
                        resolved = _resolve_zip_path(opf_dir, href)
                        media_type = elem.attrib.get("media-type", "").lower()
                        props = set(elem.attrib.get("properties", "").split())
                        manifest[item_id] = (resolved, media_type, props)
                        if "cover-image" in props and cover_id is None:
                            cover_id = item_id
                elif tag == "itemref":
                    idref = elem.attrib.get("idref")
                    if idref:
                        spine_ids.append(idref)

            files: dict[str, bytes] = {}
            sections: list[str] = []

            def read_zip_bytes(zip_path: str) -> bytes | None:
                exact = names_lower.get(zip_path.lower())
                if not exact:
                    return None
                return archive.read(exact)

            for idref in spine_ids:
                entry = manifest.get(idref)
                if not entry:
                    continue
                zip_path, media_type, _ = entry
                if "html" not in media_type and not zip_path.lower().endswith((".xhtml", ".html", ".htm")):
                    continue
                raw = read_zip_bytes(zip_path)
                if not raw:
                    continue
                source = raw.decode("utf-8", errors="replace")
                page_url = _EPUB_ORIGIN + quote(zip_path, safe="/")
                chapter_md, assets = body_markdown(source, page_url)
                for target_path, asset_url in assets.items():
                    parsed = urlparse(asset_url)
                    if parsed.scheme in {"http", "https"} and parsed.netloc == "epub.local":
                        asset_zip_path = unquote(parsed.path).lstrip("/")
                        asset_bytes = read_zip_bytes(asset_zip_path)
                        if asset_bytes:
                            files[target_path] = asset_bytes
                        else:
                            chapter_md = re.sub(rf"!\[[^\]]*\]\({re.escape(target_path)}\)", "", chapter_md)
                    else:
                        chapter_md = re.sub(rf"!\[[^\]]*\]\({re.escape(target_path)}\)", "", chapter_md)
                chapter_md = chapter_md.strip()
                if chapter_md:
                    sections.append(chapter_md)

            if cover_id and cover_id in manifest:
                cover_zip_path, _, _ = manifest[cover_id]
                cover_bytes = read_zip_bytes(cover_zip_path)
                if cover_bytes:
                    cover_ext = Path(cover_zip_path).suffix.lower() or ".jpg"
                    if cover_ext in IMAGES:
                        cover_asset = asset_path(_EPUB_ORIGIN + quote(cover_zip_path, safe="/"), cover_ext)
                        if cover_asset not in files:
                            files[cover_asset] = cover_bytes
                            sections.insert(0, f"![Cover]({cover_asset})")

            if not sections:
                raise ValueError("no readable chapters")

            markdown = normalize("\n\n".join(sections)).strip()
            if not markdown:
                raise ValueError("no readable content")
            byline = ", ".join(authors) if authors else None
    except (zipfile.BadZipFile, ET.ParseError, OSError, ValueError) as error:
        raise ImportFailure("saving", "Could not read this EPUB.", code="epub_failed", detail=str(error)) from error
    return Document(markdown, title, byline, files)


def _text(data: bytes) -> str:
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ImportFailure("saving", "the file is not UTF-8 text") from error
