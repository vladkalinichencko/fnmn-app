"""Any PDF through the book pipeline in server/pdf-book.

Every page goes to DeepSeek-OCR-2, the assembler joins that OCR with the PDF
text layer, footnotes and formulas the assembler doubts go back to the model,
the assembler runs again with those answers, and the export checks the result.
The steps run in the pinned `.venv-ocr` environment and take seconds per page.
"""

from __future__ import annotations

import hashlib
import json
import re
import shutil
import subprocess
import tempfile
import threading
from collections.abc import Callable
from pathlib import Path

import pymupdf

from net.web import Web
from package import Document, ImportFailure, Report

_PIPELINE = Path(__file__).resolve().parents[1] / "pdf-book"
_PYTHON = Path(__file__).resolve().parents[2] / ".venv-ocr" / "bin" / "python"
_CACHE = Path.home() / "Library" / "Application Support" / "REED" / "pdf-cache"
_HEADING = re.compile(r"^(#+) (.+)$", re.MULTILINE)
_OCR = threading.Lock()
MUPDF_LOCK = threading.Lock()


def read(url: str, web: Web, report: Report) -> Document:
    report("fetchingPage", None, None)
    return transcribe(web.bytes(url), None, None, report)


def transcribe(pdf: bytes, title: str | None, authors: str | None, report: Report) -> Document:
    """One PDF at a time: two copies of the OCR model do not fit in memory together.
    Work lives under `_CACHE/<sha256>` so interrupted or failed runs resume without repeating OCR."""
    report("waitingForOCR", None, None)
    digest = hashlib.sha256(pdf).hexdigest()
    root = _CACHE / digest
    with _OCR:
        root.mkdir(parents=True, exist_ok=True)
        source = root / "document.pdf"
        if not source.exists() or source.stat().st_size != len(pdf):
            incoming = root / "document.pdf.incoming"
            incoming.write_bytes(pdf)
            incoming.replace(source)
        with MUPDF_LOCK, pymupdf.open(source) as document:
            pages = len(document)
            metadata = document.metadata or {}
            title = title or (metadata.get("title") or "").strip() or None
            authors = authors or (metadata.get("author") or "").strip() or None
        ocr, book = root / "ocr", root / "book.md"
        _step(report, "ocr", pages, lambda: _count(ocr, r"page-\d+\.json"), "run-ocr2.py", source, ocr)
        _step(report, "assembly", None, None, "assemble-book.py", source, ocr, book, "--draft")
        draft = json.loads(book.with_suffix(".validation.json").read_text())["ocr"]
        candidates = book.with_suffix(".candidates.json")
        inputs = candidates.read_bytes()
        revision = hashlib.sha256(inputs)
        for page in json.loads(inputs):
            for issue in page["issues"]:
                if image := issue.get("image"):
                    revision.update((root / image).read_bytes())
        corrections = root / revision.hexdigest()
        overrides: list[Path | str] = []
        for kind in ("footnote", "formula"):
            total = draft[f"{kind}s"]
            if not total:
                continue
            output = corrections / f"{kind}-overrides.json"
            _step(report, f"{kind}s", total, lambda kind=kind: _count(corrections / f"{kind}-ocr", r".+\.json"),
                  f"run-{kind}-ocr.py", candidates, output)
            overrides.extend((f"--{kind}-overrides", output))
        _step(report, "assembly", None, None, "assemble-book.py", source, ocr, book, *overrides)
        heading = _ensure_heading(book, title)
        config = root / "book.json"
        config.write_text(json.dumps({"title": title or heading, "authors": authors or "", "content_start": heading}))

        def release_cache() -> None:
            with _OCR:
                shutil.rmtree(root, ignore_errors=True)

        with tempfile.TemporaryDirectory(dir=root) as folder:
            exported = Path(folder)
            _step(report, "export", None, None, "export-app-book.py", book, config, exported, "--allow-warnings")
            files = {f"assets/{path.name}": path.read_bytes() for path in (exported / "assets").iterdir() if path.is_file()}
            return Document((exported / "content.md").read_text(), title or heading, authors, files, on_stored=release_cache)


def _step(report: Report, stage: str, total: int | None, done: Callable[[], int] | None, script: str, *args: Path | str) -> None:
    if total == 0:
        return
    initial = done() if done is not None else (0 if total else None)
    report(stage, initial, total)
    command = [str(_PYTHON), str(_PIPELINE / script), *map(str, args)]
    with tempfile.TemporaryFile() as errors:
        process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=errors)
        try:
            while process.poll() is None:
                report(stage, done() if done else initial, total)
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    continue
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
        if process.returncode != 0:
            errors.seek(max(0, errors.tell() - 8192))
            message = errors.read().decode(errors="replace").strip()
            raise ImportFailure(stage, message.splitlines()[-1] if message else f"{script} failed")
    report(stage, total, total)


def _count(directory: Path, pattern: str) -> int:
    if not directory.exists():
        return 0
    return sum(bool(re.fullmatch(pattern, path.name)) for path in directory.iterdir())


def _ensure_heading(book: Path, title: str | None) -> str:
    text = book.read_text()
    match = _HEADING.search(text)
    if match:
        return match.group(2).strip()
    heading = title or "Document"
    book.write_text(f"# {heading}\n\n{text}")
    return heading
