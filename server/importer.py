"""Turn one link or file into a REED delivery: classify it, read it with its adapter, package it."""

from __future__ import annotations

from pathlib import Path

from adapters import article, file, youtube
from adapters.registry import ADAPTERS
from net.web import Web
from package import Delivery, ImportFailure, Report, package, package_file
from sources import NAMES, source_kind


def import_link(url: str, folders: list[str], web: Web, report: Report = lambda *_: None) -> Delivery:
    kind = source_kind(url)
    if kind is None:
        raise ImportFailure("fetchingPage", "link must be an absolute HTTP or HTTPS address")
    if kind not in ADAPTERS:
        raise ImportFailure("saving", f"{NAMES[kind]} is recognized, but the server does not prepare it yet.")
    try:
        content = ADAPTERS[kind](url, web, report)
    except ImportFailure:
        raise
    except ValueError as error:
        raise ImportFailure("saving", str(error)) from error
    except OSError as error:
        raise ImportFailure("fetchingPage", str(error)) from error
    try:
        return package(url, content, folders)
    except ValueError as error:
        raise ImportFailure("saving", str(error)) from error


def import_file(name: str, data: bytes, web: Web, report: Report = lambda *_: None) -> Delivery:
    try:
        content = file.read(name, data, web, report)
    except ImportFailure:
        raise
    except (OSError, ValueError) as error:
        raise ImportFailure("saving", str(error)) from error
    try:
        return package_file(name, data, content)
    except ValueError as error:
        raise ImportFailure("saving", str(error)) from error


def link_title(url: str, web: Web) -> str | None:
    return article.title(url, web)


def download_video(url: str, folder: Path, report: Report) -> Path:
    return youtube.download(url, folder, report)


def import_captions(url: str, folders: list[str], report: Report = lambda *_: None) -> Delivery:
    try:
        video = youtube.fetch_captions(url, report)
    except ImportFailure:
        raise
    except (OSError, ValueError) as error:
        raise ImportFailure("fetchingAssets", str(error)) from error
    try:
        return package(url, video, folders)
    except ValueError as error:
        raise ImportFailure("saving", str(error)) from error
