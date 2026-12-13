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
import sys
import tempfile
import threading
import time
from collections.abc import Callable
from pathlib import Path

import pymupdf

from net.web import Web
from package import Document, ImportFailure, Report, UserIssue

_PIPELINE = Path(__file__).resolve().parents[1] / "pdf-book"
_PYTHON = Path(__file__).resolve().parents[2] / ".venv-ocr" / "bin" / "python"
_CACHE = Path.home() / "Library" / "Application Support" / "REED" / "pdf-cache"
_HEADING = re.compile(r"^(#+) (.+)$", re.MULTILINE)
_OCR = threading.Lock()
MUPDF_LOCK = threading.Lock()


def _formula_jobs(candidates: list) -> list:
    """`math_issues` lives beside the pipeline scripts, which import each other by bare name; the
    path is on `sys.path` only for this import so the rest of the process never sees it."""
    sys.path.insert(0, str(_PIPELINE))
    try:
        from math_issues import formula_jobs
    finally:
        sys.path.remove(str(_PIPELINE))
    return formula_jobs(candidates)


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
        _first_assembly(report, source, ocr, book)
        candidates = json.loads(book.with_suffix(".candidates.json").read_text())
        footnotes = root / "footnote-overrides.json"
        formulas = root / "formula-overrides.json"
        footnote_total = sum(issue["type"] == "footnote_needs_ocr" for page in candidates for issue in page["issues"])
        _step(report, "footnotes", footnote_total, lambda: _count(root / "footnote-ocr", r".+\.json"),
              "run-footnote-ocr.py", book.with_suffix(".candidates.json"), footnotes)
        _step(report, "formulas", len(_formula_jobs(candidates)), lambda: _count(root / "formula-ocr", r".+\.json"),
              "run-formula-ocr.py", book.with_suffix(".candidates.json"), formulas)
        _step(report, "assembly", None, None, "assemble-book.py", source, ocr, book,
              "--footnote-overrides", footnotes, "--formula-overrides", formulas)
        heading = _ensure_heading(book, title)
        config = root / "book.json"
        config.write_text(json.dumps({"title": title or heading, "authors": authors or "", "content_start": heading}))
        exported = root / "app"
        _step(report, "export", None, None, "export-app-book.py", book, config, exported, "--allow-warnings")
        warnings = _export_warnings(exported / "validation.json")
        files = {f"assets/{path.name}": path.read_bytes() for path in (exported / "assets").iterdir() if path.is_file()}
        result = Document((exported / "content.md").read_text(), title or heading, authors, files, warnings=warnings)
        shutil.rmtree(root, ignore_errors=True)
        return result


def _export_warnings(validation_path: Path) -> tuple[UserIssue, ...]:
    if not validation_path.exists():
        return ()
    validation = json.loads(validation_path.read_text(encoding="utf-8"))
    found = list(validation.get("warnings") or [])
    if not found:
        return ()
    preview = ", ".join(str(item) for item in found[:6])
    suffix = f" (+{len(found) - 6} more)" if len(found) > 6 else ""
    return (
        UserIssue(
            code="pdf_warnings",
            summary="Imported with minor PDF formatting issues",
            detail=f"PDF export warnings ({len(found)}): {preview}{suffix}",
        ),
    )


def _first_assembly(report: Report, source: Path, ocr: Path, book: Path) -> None:
    """The first pass may fail validation on exactly the footnotes and formulas the next steps re-read."""
    try:
        _step(report, "assembly", None, None, "assemble-book.py", source, ocr, book)
    except ImportFailure:
        if not book.with_suffix(".candidates.json").exists():
            raise


def _step(report: Report, stage: str, total: int | None, done: Callable[[], int] | None, script: str, *args: Path | str) -> None:
    if total == 0:
        return
    initial = done() if done is not None else (0 if total else None)
    report(stage, initial, total)
    with tempfile.TemporaryDirectory() as logs:
        out, err = Path(logs) / "out.log", Path(logs) / "err.log"
        with out.open("w") as stdout, err.open("w") as stderr:
            process = subprocess.Popen([str(_PYTHON), str(_PIPELINE / script), *map(str, args)],
                                       stdout=stdout, stderr=stderr)
            while process.poll() is None:
                if done is not None:
                    report(stage, done(), total)
                time.sleep(2)
        error = err.read_text(errors="replace")
    if process.returncode != 0:
        raise ImportFailure(stage, error.strip().splitlines()[-1] if error.strip() else f"{script} failed")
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
