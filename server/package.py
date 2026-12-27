"""The adapter contract and the one delivery format REED imports.

Every adapter is `read(url, web, report) -> Document | Video`. It reports its
stage through `report` and stops with ImportFailure. `package` turns either
content into a Delivery: the JSON the app decodes as `ImportPackage` and the
files its Markdown names. `write_delivery` lays a delivery out as one
uncompressed tar, `package.json` first, which the app reads in one pass.
"""

from __future__ import annotations

import filecmp
import hashlib
import io
import json
import shutil
import tarfile
from collections.abc import Callable, Iterable, Sequence
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

from markdown import material_title, normalize
from net.errors import BrowserError, DnsError, FetchError, HttpStatusError, NetworkError, SizeLimitError

Report = Callable[[str, int | None, int | None], None]
"""stage, done, total: e.g. ("ocr", 40, 380) or ("fetchingPage", None, None)."""


@dataclass(frozen=True)
class UserIssue:
    code: str
    summary: str
    detail: str
    retry_action: str | None = None

    def to_dict(self) -> dict[str, str | None]:
        return {
            "code": self.code,
            "summary": self.summary,
            "detail": self.detail,
            "retry_action": self.retry_action,
        }


class ImportFailure(Exception):
    def __init__(
        self,
        phase: str,
        reason: str,
        *,
        code: str | None = None,
        detail: str | None = None,
        retry_action: str | None = None,
    ):
        self.phase = phase
        self.reason = reason
        self.code = code
        self.detail = detail
        self.retry_action = retry_action
        super().__init__(f"{phase}: {reason}")


def describe_error(error: BaseException, url: str = "", *, default_retry: str | None = "retry_import") -> UserIssue:
    if isinstance(error, ImportFailure) and error.code is not None:
        detail = error.detail or _with_url(str(error), url)
        return UserIssue(error.code, error.reason, detail, error.retry_action)
    raw_detail = _with_url(str(error), url)
    cause: BaseException = error
    if isinstance(error, ImportFailure) and isinstance(error.__cause__, FetchError):
        cause = error.__cause__
    if isinstance(cause, DnsError):
        return UserIssue("dns_error", "Site could not be reached", raw_detail, default_retry)
    if isinstance(cause, HttpStatusError):
        if cause.status in {401, 402, 403}:
            return UserIssue("access_denied", "Page requires login or subscription", raw_detail, default_retry)
        if cause.status in {404, 410}:
            return UserIssue("not_found", "Page was not found", raw_detail, None)
        if cause.status == 429:
            return UserIssue("rate_limited", "Site temporarily rate-limited requests", raw_detail, default_retry)
        if cause.status >= 500:
            return UserIssue("site_unavailable", "Site is temporarily unavailable", raw_detail, default_retry)
        return UserIssue(f"http_{cause.status}", f"Site returned an error (HTTP {cause.status})", raw_detail, default_retry)
    if isinstance(cause, SizeLimitError):
        return UserIssue("size_limit", "File or page is too large to import", raw_detail, None)
    if isinstance(cause, NetworkError):
        return UserIssue("network_error", "Site could not be reached", raw_detail, default_retry)
    if isinstance(cause, BrowserError):
        return UserIssue("browser_error", "Could not load page in browser", raw_detail, default_retry)
    if isinstance(error, ImportFailure):
        return _describe_import_failure(error, raw_detail, default_retry)
    if isinstance(error, ValueError):
        if "article markdown is empty" in str(error).lower():
            return UserIssue("extraction_failed", "Could not extract article text", raw_detail, default_retry)
        return UserIssue("import_failed", str(error) or "Could not extract article text", raw_detail, default_retry)
    if isinstance(error, OSError):
        return UserIssue("network_error", "Site could not be reached", raw_detail, default_retry)
    return UserIssue("internal_error", "Server could not complete the request", raw_detail, default_retry)


def _describe_import_failure(error: ImportFailure, raw_detail: str, default_retry: str | None) -> UserIssue:
    lower = error.reason.lower()
    if "error page" in lower:
        if "404" in lower or "not found" in lower:
            return UserIssue("not_found", "Page was not found", raw_detail, None)
        return UserIssue("error_page", "Site returned an error page", raw_detail, default_retry)
    if "article markdown is empty" in lower:
        return UserIssue("extraction_failed", "Could not extract article text", raw_detail, default_retry)
    if "must be an absolute http" in lower:
        return UserIssue("invalid_url", "Link is not a valid web address", raw_detail, None)
    if "does not prepare it yet" in lower:
        return UserIssue("unsupported_source", error.reason, raw_detail, None)
    if "does not read" in lower and "files" in lower:
        return UserIssue("unsupported_file", error.reason, raw_detail, None)
    if "not utf-8 text" in lower:
        return UserIssue("invalid_encoding", "File is not readable UTF-8 text", raw_detail, None)
    if any(token in lower for token in ("401", "403", "forbidden", "unauthorized")):
        return UserIssue("access_denied", "Page requires login or subscription", raw_detail, default_retry)
    if "429" in lower or "too many requests" in lower:
        return UserIssue("rate_limited", "Site temporarily rate-limited requests", raw_detail, default_retry)
    if "404" in lower or "not found" in lower:
        return UserIssue("not_found", "Page was not found", raw_detail, None)
    if error.phase == "downloadingVideo":
        return UserIssue("video_download_failed", "Video could not be downloaded", raw_detail, default_retry)
    if error.phase in {"ocr", "assembly", "footnotes", "formulas", "export"}:
        return UserIssue("pdf_failed", "Could not extract text from PDF", raw_detail, default_retry)
    if error.phase == "narrating":
        return UserIssue("narration_failed", error.reason, raw_detail, "retry_narration")
    if error.phase == "fetchingPage":
        return UserIssue("fetch_failed", "Site could not be reached", raw_detail, default_retry)
    return UserIssue("extraction_failed", "Could not extract article text", raw_detail, default_retry)


def _with_url(detail: str, url: str) -> str:
    if url and url not in detail:
        return f"{detail} ({url})"
    return detail


@dataclass
class Document:
    markdown: str
    title: str | None = None
    author: str | None = None
    files: dict[str, bytes] = field(default_factory=dict)
    publisher: dict | None = None
    """The app's `PageSource`: the page that stands for the publisher, and its name when the site gives one."""
    warnings: tuple[UserIssue, ...] = ()
    on_stored: Callable[[], None] | None = None


@dataclass
class Video:
    video_id: str
    title: str
    author: str | None = None
    cues: Sequence[tuple[float, str]] = ()
    page: str | None = None
    """The address the video was read from. The file a download makes from it plays offline; the page also
    stands for Open Original. YouTube videos leave it out, because their id names both."""
    warnings: tuple[UserIssue, ...] = ()


@dataclass
class Hub:
    title: str
    url: str
    author: str | None = None
    publisher: dict | None = None
    warnings: tuple[UserIssue, ...] = ()


@dataclass
class Delivery:
    package: dict
    """The app's `ImportPackage`."""
    files: dict[str, bytes] = field(default_factory=dict)
    """Relative path in the Markdown -> the file's bytes."""
    on_stored: Callable[[], None] | None = None


PACKAGE_NAME = "package.json"


def package(url: str, content: Document | Video | Hub, folders: list[str]) -> Delivery:
    if isinstance(content, Video):
        return Delivery(_video_package(content, folders))
    if isinstance(content, Hub):
        return Delivery(_hub_package(content, folders))
    fallback = urlparse(url).netloc
    return Delivery(_document_package(stable_id("article", url), url, content, folders, fallback), content.files, content.on_stored)


def file_id(data: bytes) -> str:
    """A material made from a file is known by the file's bytes, so the same file sent again replaces it.
    The phone names a file it keeps without the server the same way."""
    return "file:" + hashlib.sha256(data).hexdigest()


def package_file(name: str, data: bytes, document: Document) -> Delivery:
    """A material made from a file has no page: its original is the file, which the phone keeps in `originals/`."""
    return Delivery(_document_package(file_id(data), None, document, [], Path(name).stem or name), document.files, document.on_stored)


def file_delivery(name: str, data: bytes) -> Delivery:
    """What a file becomes when nothing could be made of it: a material with no text whose original is the file."""
    return Delivery({
        "version": 1,
        "material": {"id": file_id(data), "kind": "link", "title": Path(name).stem or name},
        "sections": [],
        "blocks": [],
        "folders": [],
    })


def link_delivery(url: str, title: str | None, folders: list[str]) -> Delivery:
    """What a link becomes when nothing could be made of it: a material with no text whose original is the
    page. Its id is the one the app has always given a saved link, so its albums and marks stay with it."""
    parsed = urlparse(url)
    return Delivery({
        "version": 1,
        "material": {
            "id": f"link:{url}",
            "kind": "link",
            "title": title or (parsed.netloc + parsed.path).rstrip("/") or url,
            "sourceURL": url,
        },
        "sections": [],
        "blocks": [],
        "folders": folders,
    })


def book_delivery(folder: Path) -> Delivery:
    """A book the PDF pipeline exported (`content.md`, `metadata.json`, `assets/`) as a delivery like any other:
    its text is the body, whose headings are its table of contents, and its authors the byline. It has no page
    on the web: its original is the PDF, kept beside the delivery. The id stays `book:<source name>`, as the app
    has always called the book."""
    metadata = json.loads((folder / "metadata.json").read_text(encoding="utf-8"))
    body = (folder / metadata["content_file"]).read_text(encoding="utf-8")
    files = {
        path.relative_to(folder).as_posix(): path.read_bytes()
        for path in sorted((folder / metadata["assets_directory"]).rglob("*"))
        if path.is_file() and not path.name.startswith(".")
    }
    return Delivery(
        {
            "version": 1,
            "material": {
                "id": f"book:{metadata['source_name']}",
                "kind": "book",
                "title": metadata["title"],
                "byline": ", ".join(metadata.get("authors", [])) or None,
            },
            "sections": [],
            "blocks": [],
            "folders": [],
            "body": body,
        },
        files,
    )


def item_folder_name(material_id: str) -> str:
    return hashlib.sha256(material_id.encode()).hexdigest()


def delivery_name(material_id: str) -> str:
    return item_folder_name(material_id) + ".tar"


def asset_path(seed: str, suffix: str = "", prefix: str = "") -> str:
    """A file's name inside a delivery: the hash of what it came from, so the same picture keeps its name."""
    return f"assets/{prefix}{hashlib.sha256(seed.encode()).hexdigest()[:16]}{suffix}"


def place_original(library: Path, delivery: str, original: Path) -> None:
    """The file a material was made from goes to `originals/`, named like its delivery with its own extension,
    where the app finds it for Open Original."""
    path = library / "originals" / (Path(delivery).stem + original.suffix.lower())
    path.parent.mkdir(parents=True, exist_ok=True)
    incoming = path.with_name(path.name + ".incoming")
    shutil.copyfile(original, incoming)
    replace_if_changed(incoming, path)


def _validate_member_name(name: str) -> None:
    member = Path(name)
    if not member.parts or member.is_absolute() or ".." in member.parts or member.as_posix() != name:
        raise ValueError(f"invalid delivery path: {name}")


def write_item_folder(folder: Path, delivery: Delivery) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    seen: dict[str, Path | bytes | None] = {PACKAGE_NAME: None}
    for name, source in delivery.files.items():
        _validate_member_name(name)
        if name in seen:
            if seen[name] == source:
                continue
            raise ValueError(f"the delivery names {name} twice")
        seen[name] = source
        target = folder / name
        target.parent.mkdir(parents=True, exist_ok=True)
        incoming = target.with_name(target.name + ".incoming")
        if isinstance(source, bytes):
            incoming.write_bytes(source)
        else:
            shutil.copyfile(source, incoming)
        replace_if_changed(incoming, target)
    write_if_changed(folder / PACKAGE_NAME, json.dumps(delivery.package, ensure_ascii=False).encode("utf-8"))
    if delivery.on_stored:
        delivery.on_stored()
        delivery.on_stored = None


def folder_contains_article(folder: Path, material_id: str, changed_ns: int) -> bool:
    package_path = folder / PACKAGE_NAME
    if not package_path.is_file():
        return False
    data = json.loads(package_path.read_text(encoding="utf-8"))
    material = data.get("material") if isinstance(data, dict) else None
    if not isinstance(material, dict) or material.get("id") != material_id or material.get("kind") != "article":
        return False
    body = data.get("body")
    return bool((isinstance(body, str) and body.strip()) or data.get("blocks")) and package_path.stat().st_ctime_ns == changed_ns


def read_item_folder(folder: Path) -> Delivery:
    package_path = folder / PACKAGE_NAME
    if not package_path.is_file():
        raise ValueError(f"{folder.name} is missing {PACKAGE_NAME}")
    package = json.loads(package_path.read_text(encoding="utf-8"))
    files: dict[str, bytes] = {}
    for entry in sorted(folder.rglob("*")):
        if not entry.is_file():
            continue
        relative = entry.relative_to(folder).as_posix()
        if relative in {PACKAGE_NAME, "state.json"} or relative.endswith(".incoming"):
            continue
        files[relative] = entry.read_bytes()
    return Delivery(package, files)


def write_delivery(path: Path, delivery: Delivery) -> None:
    write_delivery_from(path, delivery.package, delivery.files.items())
    if delivery.on_stored:
        delivery.on_stored()
        delivery.on_stored = None


def write_delivery_from(path: Path, package: dict, files: Iterable[tuple[str, Path | bytes]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    incoming = path.with_suffix(".incoming")
    seen: dict[str, Path | bytes | None] = {PACKAGE_NAME: None}
    try:
        with tarfile.open(incoming, "w", format=tarfile.USTAR_FORMAT) as archive:
            _add(archive, PACKAGE_NAME, json.dumps(package, ensure_ascii=False).encode())
            for name, source in files:
                _validate_member_name(name)
                if name in seen:
                    if seen[name] == source:
                        continue
                    raise ValueError(f"the delivery names {name} twice")
                seen[name] = source
                if isinstance(source, bytes):
                    _add(archive, name, source)
                else:
                    _add_path(archive, name, source)
        replace_if_changed(incoming, path)
    except Exception:
        incoming.unlink(missing_ok=True)
        raise


def write_if_changed(path: Path, blob: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    incoming = path.with_name(path.name + ".incoming")
    incoming.write_bytes(blob)
    replace_if_changed(incoming, path)


def replace_if_changed(incoming: Path, path: Path) -> None:
    """The library lives in iCloud Drive: a file written beside its place and renamed over it is a new version
    of the same file, where writing over a file iCloud is still syncing leaves a numbered copy. An unchanged
    file is not touched at all, so iCloud uploads only what changed."""
    if path.exists() and filecmp.cmp(incoming, path, shallow=False):
        incoming.unlink()
    else:
        incoming.replace(path)


@lru_cache(maxsize=128)
def contains_article(path: Path, material_id: str, changed_ns: int) -> bool:
    with tarfile.open(path, "r:") as archive:
        member = archive.next()
        if not member or member.name != PACKAGE_NAME or not member.isfile():
            return False
        source = archive.extractfile(member)
        if source is None:
            return False
        data = json.load(source)
    material = data.get("material") if isinstance(data, dict) else None
    if not isinstance(material, dict) or material.get("id") != material_id or material.get("kind") != "article":
        return False
    body = data.get("body")
    return bool((isinstance(body, str) and body.strip()) or data.get("blocks")) and path.stat().st_ctime_ns == changed_ns


def read_delivery(path: Path) -> Delivery:
    with tarfile.open(path, "r:") as archive:
        members = archive.getmembers()
        if not members or members[0].name != PACKAGE_NAME:
            raise ValueError(f"{path.name} does not start with {PACKAGE_NAME}")
        package_file = archive.extractfile(members[0])
        if package_file is None:
            raise ValueError(f"{path.name} has unreadable {PACKAGE_NAME}")
        package = json.loads(package_file.read())
        files: dict[str, bytes] = {}
        for member in members[1:]:
            extracted = archive.extractfile(member)
            if extracted is not None:
                files[member.name] = extracted.read()
    return Delivery(package, files)


def _add(archive: tarfile.TarFile, name: str, blob: bytes) -> None:
    info = tarfile.TarInfo(name)
    info.size = len(blob)
    info.mode = 0o644
    archive.addfile(info, io.BytesIO(blob))


def _add_path(archive: tarfile.TarFile, name: str, path: Path) -> None:
    if not path.exists():
        raise FileNotFoundError(f"the delivery names {name}, which is not there")
    info = archive.gettarinfo(str(path), arcname=name)
    info.mode = 0o644
    with path.open("rb") as file:
        archive.addfile(info, file)


def stable_id(prefix: str, value: str) -> str:
    return f"{prefix}:{hashlib.sha256(value.encode()).hexdigest()[:24]}"


def _document_package(material_id: str, url: str | None, document: Document, folders: list[str], fallback: str) -> dict[str, Any]:
    if not document.markdown.strip():
        raise ValueError("article markdown is empty")
    body = normalize(document.markdown)
    material: dict[str, Any] = {
        "id": material_id,
        "kind": "article",
        "title": material_title(document.title, body, fallback),
        "sourceURL": url,
        "byline": document.author,
    }
    if document.publisher:
        material["source"] = document.publisher
    payload: dict[str, Any] = {
        "version": 1,
        "material": material,
        "sections": [],
        "blocks": [],
        "folders": folders,
        "body": body,
    }
    if document.warnings:
        payload["warnings"] = [warning.to_dict() for warning in document.warnings]
    return payload


def _video_package(video: Video, folders: list[str]) -> dict[str, Any]:
    material_id = f"youtube:{video.video_id}"
    section_id = stable_id("section", f"{material_id}:video")
    player_id = stable_id("block", f"{material_id}:video")
    page = video.page or f"https://www.youtube.com/watch?v={video.video_id}"
    embed = None if video.page else f"https://www.youtube.com/embed/{video.video_id}"
    blocks = [_block(player_id, section_id, "video", video.title, embed, 0.0)]
    for index, (start, text) in enumerate(video.cues):
        cue_id = stable_id("block", f"{material_id}:cue:{index}:{start}:{text}")
        blocks.append(_block(cue_id, section_id, "transcript", text, None, start))
    payload: dict[str, Any] = {
        "version": 1,
        "material": {
            "id": material_id,
            "kind": "video",
            "title": video.title,
            "sourceURL": page,
            "byline": video.author,
        },
        "sections": [{"id": section_id, "parentID": None, "title": video.title, "level": 1, "firstBlockID": player_id}],
        "blocks": blocks,
        "folders": folders,
        "body": "\n\n".join(text for _, text in video.cues),
    }
    if video.warnings:
        payload["warnings"] = [warning.to_dict() for warning in video.warnings]
    return payload


def _hub_package(hub: Hub, folders: list[str]) -> dict[str, Any]:
    material_id = stable_id("hub", hub.url)
    publisher = hub.publisher or {"name": hub.title, "homepage": hub.url}
    payload: dict[str, Any] = {
        "version": 1,
        "material": {
            "id": material_id,
            "kind": "hub",
            "title": hub.title,
            "sourceURL": hub.url,
            "byline": hub.author,
            "source": publisher,
        },
        "sections": [],
        "blocks": [],
        "folders": folders,
        "body": None,
    }
    if hub.warnings:
        payload["warnings"] = [warning.to_dict() for warning in hub.warnings]
    return payload


def _block(block_id: str, section_id: str, kind: str, text: str, media_url: str | None, start: float) -> dict:
    return {
        "id": block_id,
        "sectionID": section_id,
        "kind": kind,
        "html": text,
        "sourceFragment": None,
        "mediaURL": media_url,
        "startSeconds": start,
    }
