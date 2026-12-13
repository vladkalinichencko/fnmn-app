"""A YouTube video with its captions as timed transcript cues.

yt-dlp reads the title, the channel and one caption track on the server. A video
without any caption track still plays; a caption track that fails to download
still returns a playable video carrying a structured captions warning so the app
can retry captions independently.
"""

from __future__ import annotations

import html
import os
import re
import tempfile
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

from lxml import html as lxml_html
from lxml.etree import LxmlError

from markdown import page_title
from net.web import Web
from package import Hub, ImportFailure, ImportWarning, Report, Video

_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")
_OPTIONS = {"skip_download": True, "noplaylist": True, "quiet": True, "noprogress": True,
            "js_runtimes": {"node": {"path": "node"}}}


def _options() -> dict[str, Any]:
    """Bulk playlist imports can trip YouTube's bot check; REED_YT_COOKIES points yt-dlp at a
    cookies.txt export when plain requests start failing."""
    options: dict[str, Any] = dict(_OPTIONS)
    cookies = os.environ.get("REED_YT_COOKIES")
    if cookies:
        options["cookiefile"] = cookies
    return options


def read(url: str, web: Web, report: Report) -> Video | Hub:
    video_id = video_id_from_url(url)
    if video_id is None:
        if is_hub_url(url):
            report("fetchingPage", None, None)
            return _hub(url, web)
        raise ValueError("YouTube address has no video id")
    watch_url = f"https://www.youtube.com/watch?v={video_id}"
    report("fetchingPage", None, None)
    info = _info(watch_url)
    title = (info.get("title") or "").strip() or video_id
    author = (info.get("uploader") or info.get("channel") or "").strip() or None
    language = _caption_language(info)
    if language is None:
        return Video(video_id, title, author)
    report("fetchingAssets", None, None)
    try:
        cues = _download_cues(watch_url, language)
    except (OSError, ValueError, RuntimeError) as error:
        warning = ImportWarning(
            code="captions_unavailable",
            summary="Captions could not be loaded",
            detail=str(error),
            retry_action="retry_captions",
        )
        return Video(video_id, title, author, cues=(), warnings=(warning,))
    return Video(video_id, title, author, cues)


def fetch_captions(url: str, report: Report = lambda *_: None) -> Video:
    video_id = video_id_from_url(url)
    if video_id is None:
        raise ImportFailure(
            "fetchingPage",
            "Link is not a YouTube video",
            code="invalid_url",
            detail=f"YouTube address has no video id: {url}",
            retry_action=None,
        )
    watch_url = f"https://www.youtube.com/watch?v={video_id}"
    report("fetchingPage", None, None)
    info = _info(watch_url)
    title = (info.get("title") or "").strip() or video_id
    author = (info.get("uploader") or info.get("channel") or "").strip() or None
    language = _caption_language(info)
    if language is None:
        raise ImportFailure(
            "fetchingAssets",
            "This video has no captions available",
            code="captions_missing",
            detail=f"no caption track listed for {watch_url}",
            retry_action=None,
        )
    report("fetchingAssets", None, None)
    try:
        cues = _download_cues(watch_url, language)
    except (OSError, ValueError, RuntimeError) as error:
        raise ImportFailure(
            "fetchingAssets",
            "Captions could not be loaded",
            code="captions_unavailable",
            detail=str(error),
            retry_action="retry_captions",
        ) from error
    if not cues:
        raise ImportFailure(
            "fetchingAssets",
            "Captions could not be loaded",
            code="captions_unavailable",
            detail=f"caption track {language} produced no cues for {watch_url}",
            retry_action="retry_captions",
        )
    return Video(video_id, title, author, cues)


def download(url: str, folder: Path, report: Report) -> Path:
    """Saves the video as one mp4 up to 720p, so the phone can play it offline in the system player. Any address
    yt-dlp reads works — YouTube, X, Instagram — not only the ones `video_id_from_url` names."""
    known = video_id_from_url(url)
    source = f"https://www.youtube.com/watch?v={known}" if known else url
    name = known or re.sub(r"[^A-Za-z0-9_-]+", "-", urlparse(url).path).strip("-") or "video"

    def progress(state: dict) -> None:
        if state.get("status") == "downloading":
            total = state.get("total_bytes") or state.get("total_bytes_estimate")
            report("downloadingVideo", int(state.get("downloaded_bytes") or 0) >> 20, int(total) >> 20 if total else None)

    options: Any = {
        **_options(),
        "skip_download": False,
        "format": "bv*[ext=mp4][height<=720]+ba[ext=m4a]/b[ext=mp4][height<=720]/b[ext=mp4]",
        "merge_output_format": "mp4",
        "outtmpl": str(folder / f"{name}.%(ext)s"),
        "progress_hooks": [progress],
    }
    import yt_dlp

    report("downloadingVideo", None, None)
    try:
        with yt_dlp.YoutubeDL(options) as ydl:
            ydl.download([source])
    finally:
        for leftover in folder.glob(f"{name}.*"):
            if leftover.suffix in {".part", ".ytdl"}:
                leftover.unlink(missing_ok=True)
    file = folder / f"{name}.mp4"
    if not file.exists():
        raise ImportFailure("downloadingVideo", "yt-dlp did not produce an mp4")
    return file


def is_hub_url(url: str) -> bool:
    parsed = urlparse(url)
    host = (parsed.hostname or "").lower()
    if host != "youtube.com" and not host.endswith(".youtube.com"):
        return False
    query = parse_qs(parsed.query)
    parts = [part for part in parsed.path.split("/") if part]
    if parts and parts[0] == "playlist" and query.get("list"):
        return True
    return bool(parts and (parts[0].startswith("@") or parts[0] in {"channel", "c", "user"}))


def _hub(url: str, web: Web) -> Hub:
    parsed = urlparse(url)
    parts = [part for part in parsed.path.split("/") if part]
    fallback = parts[0] if parts and parts[0].startswith("@") else (parts[1] if len(parts) > 1 else parsed.netloc)
    title = fallback
    try:
        raw = web.page(url)
        doc = lxml_html.fromstring(re.sub(r"^\s*<\?xml[^>]*\?>", "", raw, count=1))
        found = next(iter(doc.xpath("//meta[@property='og:title']/@content")), "").strip()
        found = found or doc.xpath("string(//title)").strip()
        cleaned = re.sub(r"\s*[-–—]\s*YouTube\s*$", "", found, flags=re.IGNORECASE).strip()
        cleaned = page_title(cleaned) if cleaned else ""
        if cleaned and cleaned.lower() != "youtube":
            title = cleaned
    except (OSError, ValueError, LxmlError):
        pass
    author = parts[0] if parts and parts[0].startswith("@") else title
    return Hub(title=title, url=url, author=author, publisher={"name": title, "homepage": url})


def video_id_from_url(url: str) -> str | None:
    parsed = urlparse(url)
    host = (parsed.hostname or "").lower()
    if host == "youtu.be":
        candidate = parsed.path.strip("/").split("/")[0]
        return candidate if _ID.match(candidate) else None
    if host == "youtube.com" or host.endswith(".youtube.com"):
        query = parse_qs(parsed.query)
        if "v" in query and _ID.match(query["v"][0]):
            return query["v"][0]
        parts = [part for part in parsed.path.split("/") if part]
        if len(parts) >= 2 and parts[0] in {"embed", "shorts", "live", "v"} and _ID.match(parts[1]):
            return parts[1]
    return None


def cues_from_timedtext(payload: str) -> list[tuple[float, str]]:
    text = payload.strip()
    if not text.startswith("WEBVTT"):
        return []
    return _cues_from_vtt(text)


def _cues_from_vtt(payload: str) -> list[tuple[float, str]]:
    cues: list[tuple[float, str]] = []
    blocks = re.split(r"\n\n+", payload.strip())
    for block in blocks:
        lines = [line.strip() for line in block.splitlines() if line.strip()]
        if not lines or lines[0] == "WEBVTT":
            continue
        timing = next((line for line in lines if "-->" in line), None)
        if timing is None:
            continue
        start_stamp, end_stamp = (part.strip().split()[0] for part in timing.split("-->", 1))
        start = _vtt_seconds(start_stamp)
        end = _vtt_seconds(end_stamp)
        content_lines = [_clean(line) for line in lines if line != timing and not line.isdigit()]
        content_lines = [line for line in content_lines if line]
        if not content_lines:
            continue
        text = " ".join(content_lines)
        if end - start <= 0.05 and cues and (text == cues[-1][1] or cues[-1][1].endswith(" " + text)):
            continue
        cues.append((start, text))
    return deduplicate_cues(cues)


def deduplicate_cues(cues: list[tuple[float, str]]) -> list[tuple[float, str]]:
    """Collapses YouTube's rolling auto-caption window so each spoken phrase appears once at its first timestamp."""
    cleaned: list[tuple[float, str]] = []
    previous_words: list[str] = []
    previous_time: float | None = None
    for start, raw_text in cues:
        text = " ".join(raw_text.split())
        if not text:
            continue
        words = text.split()
        overlap = _rolling_overlap(previous_words, words, previous_time, start)
        if overlap == len(words):
            continue
        if overlap > 0:
            words = words[overlap:]
            text = " ".join(words)
        cleaned.append((start, text))
        previous_words = words
        previous_time = start
    return cleaned


def _rolling_overlap(previous: list[str], current: list[str], previous_time: float | None, current_time: float) -> int:
    if not previous or not current:
        return 0
    if previous_time is not None and current_time - previous_time > 15.0:
        return 0
    if previous == current:
        return len(current)
    max_overlap = min(len(previous), len(current))
    for size in range(max_overlap, 0, -1):
        if previous[-size:] == current[:size] and (
            size == len(current) or size == len(previous) or size >= 2 or len(" ".join(current[:size])) >= 10
        ):
            return size
    return 0


def _vtt_seconds(stamp: str) -> float:
    parts = stamp.replace(",", ".").split(":")
    values = [float(part) for part in parts]
    while len(values) < 3:
        values.insert(0, 0.0)
    hours, minutes, seconds = values[-3:]
    return hours * 3600 + minutes * 60 + seconds


def _clean(text: str) -> str:
    plain = re.sub(r"<[^>]+>", "", html.unescape(text))
    return " ".join(plain.replace("\n", " ").split())


def _info(url: str) -> dict[str, Any]:
    import yt_dlp
    from yt_dlp.utils import YoutubeDLError

    options: Any = _options()
    try:
        with yt_dlp.YoutubeDL(options) as ydl:
            info = ydl.extract_info(url, download=False)
    except YoutubeDLError as error:
        raise OSError(str(error)) from error
    if not isinstance(info, dict):
        raise ValueError("yt-dlp returned no video")
    return dict(info)


def _caption_language(info: dict) -> str | None:
    manual = info.get("subtitles") or {}
    automatic = info.get("automatic_captions") or {}
    preferred = [info.get("language") or "", "en", "en-US", "en-orig"]
    for code in preferred:
        code = str(code).lower()
        if not code:
            continue
        for tracks in (manual, automatic):
            for key in tracks:
                if key == "live_chat":
                    continue
                if key == code or key.startswith(code + "-"):
                    return key
    for tracks in (manual, automatic):
        for key in tracks:
            if key != "live_chat":
                return key
    return None


def _download_cues(url: str, language: str) -> list[tuple[float, str]]:
    import yt_dlp
    from yt_dlp.utils import YoutubeDLError

    with tempfile.TemporaryDirectory() as directory:
        options: Any = {
            **_options(),
            "writesubtitles": True,
            "writeautomaticsub": True,
            "subtitleslangs": [language],
            "subtitlesformat": "vtt",
            "outtmpl": str(Path(directory) / "%(id)s"),
        }
        try:
            with yt_dlp.YoutubeDL(options) as ydl:
                ydl.extract_info(url, download=True)
        except YoutubeDLError as error:
            raise OSError(str(error)) from error
        files = sorted(Path(directory).glob("*.vtt"))
        return cues_from_timedtext(files[0].read_text(encoding="utf-8")) if files else []
