"""Imports run as jobs so a phone can follow a book that takes hours.

A job moves queued -> running -> done | failed. While it runs, its adapter
reports the current stage and page count, which the phone reads by polling.
A link or file nothing could be made of is still done: its delivery is the
link or the file itself, and `error` says why.
Job state is persisted under `~/Library/Application Support/REED/jobs` so a
service restart or reboot restores finished deliveries and resumes interrupted work.
"""

from __future__ import annotations

import hashlib
import json
import logging
import shutil
import threading
import uuid
from concurrent.futures import CancelledError, ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from importer import download_video, import_captions, import_file, import_link, link_title
from narration import NarrationBlock, narrate_blocks
from net.retry import retrying
from net.web import LIVE
from package import (
    PACKAGE_NAME,
    Delivery,
    ImportFailure,
    describe_error,
    file_delivery,
    folder_contains_article,
    item_folder_name,
    link_delivery,
    write_delivery,
    write_if_changed,
    write_item_folder,
)

_LOG = logging.getLogger("uvicorn.error")
_FILES = Path.home() / "Library" / "Application Support" / "REED" / "jobs"
_LIBRARY = Path.home() / "Library" / "Mobile Documents" / "com~apple~CloudDocs" / "REED"

_POOL = ThreadPoolExecutor(max_workers=4)
_JOBS: dict[str, Job] = {}
_LOCK = threading.Lock()


@dataclass
class Job:
    id: str
    url: str
    folders: list[str]
    kind: str = "import"
    phase: str = "queued"
    stage: str | None = None
    done: int | None = None
    total: int | None = None
    error: str | None = None
    error_code: str | None = None
    error_detail: str | None = None
    warnings: list[dict[str, Any]] = field(default_factory=list)
    file: Path | None = None
    upload: bytes | None = None
    payload: dict[str, Any] | None = None
    digest: str | None = None
    companion: bool = False
    device: str | None = None
    gone: bool = False
    _lock: threading.Lock = field(default_factory=threading.Lock, repr=False, compare=False)

    @property
    def key(self) -> tuple:
        return self.device, self.companion, self.kind, self.url, tuple(self.folders), self.digest

    def status(self) -> dict[str, Any]:
        with self._lock:
            return {
                "id": self.id,
                "url": self.url,
                "kind": self.kind,
                "folders": list(self.folders),
                "companion": self.companion,
                "digest": self.digest,
                "phase": self.phase,
                "stage": self.stage,
                "done": self.done,
                "total": self.total,
                "error": self.error,
                "error_code": self.error_code,
                "error_detail": self.error_detail,
                "warnings": list(self.warnings),
            }


def submit(
    url: str,
    folders: list[str],
    kind: str = "import",
    upload: bytes | None = None,
    *,
    companion: bool = False,
    device: str | None = None,
) -> Job:
    digest = hashlib.sha256(upload).hexdigest() if upload is not None else None
    return _submit(Job(uuid.uuid4().hex, url, folders, kind, upload=upload, digest=digest, companion=companion, device=device))


def submit_narration(item_id: str, title: str, blocks: list[dict[str, Any]], voice: str | None = None) -> Job:
    payload = {"item_id": item_id, "title": title, "blocks": blocks, "voice": voice}
    digest = hashlib.sha256(json.dumps(payload, sort_keys=True, ensure_ascii=False).encode("utf-8")).hexdigest()
    return _submit(Job(uuid.uuid4().hex, item_id, [], kind="narration", payload=payload, digest=digest))


def _submit(job: Job) -> Job:
    """The same client finds its unfinished job or completed result again."""
    with _LOCK:
        for known in _JOBS.values():
            if known.key != job.key or known.error is not None or known.phase == "failed":
                continue
            if known.phase != "done" or _result_exists(known.file, known.kind):
                return known
        _JOBS[job.id] = job
    _save(job)
    if job.companion:
        _publish_pending(job)
    _POOL.submit(_run, job)
    return job


def _result_exists(file: Path | None, kind: str) -> bool:
    if file is None or not file.is_file():
        return False
    return kind != "narration" or (file.parent / "timeline.json").is_file()


def restore() -> None:
    folder = _FILES / "state"
    restored: list[Job] = []
    for state in sorted(folder.glob("*.json")) if folder.exists() else []:
        try:
            saved = json.loads(state.read_text(encoding="utf-8"))
            upload_path = state.with_suffix(".upload")
            file = Path(saved["file"]) if saved.get("file") else None
            if not _result_exists(file, saved["kind"]):
                file = None
            phase = saved["phase"]
            if phase == "running" or (phase == "done" and file is None):
                phase = "queued"
            upload = upload_path.read_bytes() if phase == "queued" and upload_path.exists() else None
            if upload is not None and hashlib.sha256(upload).hexdigest() != saved["digest"]:
                upload = None
            job = Job(
                id=saved["id"],
                url=saved["url"],
                folders=saved["folders"],
                kind=saved["kind"],
                phase=phase,
                stage=saved.get("stage"),
                done=saved.get("done"),
                total=saved.get("total"),
                error=saved.get("error"),
                error_code=saved.get("error_code"),
                error_detail=saved.get("error_detail"),
                warnings=list(saved.get("warnings") or []),
                file=file,
                upload=upload,
                payload=saved.get("payload"),
                digest=saved["digest"],
                companion=saved.get("companion", False),
                device=saved.get("device"),
            )
        except (OSError, KeyError, TypeError, ValueError):
            _LOG.exception("job state %s could not be restored", state)
            continue
        with _LOCK:
            if job.id not in _JOBS:
                _JOBS[job.id] = job
                restored.append(job)
    for job in restored:
        if job.phase == "queued":
            _POOL.submit(_run, job)


def find(job_id: str) -> Job | None:
    with _LOCK:
        return _JOBS.get(job_id)


def list_jobs(*, active_only: bool = False, device: str | None = None) -> list[Job]:
    with _LOCK:
        items = [job for job in _JOBS.values() if device is None or job.device == device]
    if active_only:
        return [job for job in items if job.phase in {"queued", "running"}]
    return [job for job in items if not _superseded_file_error(job)]


def _superseded_file_error(job: Job) -> bool:
    if job.kind != "file" or not job.digest or not job.error:
        return False
    material_id = f"file:{job.digest}"
    folder = _LIBRARY / "items" / item_folder_name(material_id)
    package_path = folder / PACKAGE_NAME
    try:
        info = package_path.stat()
        return info.st_mtime_ns > _state_file(job).stat().st_mtime_ns and folder_contains_article(folder, material_id, info.st_ctime_ns)
    except (OSError, ValueError):
        return False


def forget(job_id: str) -> Job | None:
    with _LOCK:
        job = _JOBS.pop(job_id, None)
    if job is not None:
        job.gone = True
        _remove_outputs(job)
        _state_file(job).unlink(missing_ok=True)
        _upload_file(job).unlink(missing_ok=True)
    return job


def _remove_outputs(job: Job) -> None:
    if job.kind == "narration":
        shutil.rmtree(_FILES / job.id, ignore_errors=True)
    elif job.file is not None:
        job.file.unlink(missing_ok=True)


def _state_file(job: Job) -> Path:
    return _FILES / "state" / f"{job.id}.json"


def _upload_file(job: Job) -> Path:
    return _state_file(job).with_suffix(".upload")


def _save(job: Job) -> None:
    if job.gone:
        return
    saved = {
        **job.status(),
        "device": job.device,
        "file": str(job.file) if job.file is not None else None,
        "payload": job.payload,
        "digest": job.digest,
    }
    state = _state_file(job)
    state.parent.mkdir(parents=True, exist_ok=True)
    upload_path = _upload_file(job)
    if job.upload is not None and not upload_path.exists():
        upload_path.write_bytes(job.upload)
    incoming = state.with_suffix(".incoming")
    incoming.write_text(json.dumps(saved), encoding="utf-8")
    incoming.replace(state)
    if job.phase in {"done", "failed"}:
        upload_path.unlink(missing_ok=True)


def _publish_pending(job: Job) -> None:
    if not _LIBRARY.exists() or job.gone:
        return
    try:
        if job.kind == "file" and job.upload is not None:
            pending = file_delivery(job.url, job.upload)
        elif job.kind == "import":
            pending = link_delivery(job.url, None, job.folders)
        else:
            return
        _publish_to_library(job, pending, job.upload, pending=True)
    except (OSError, ImportFailure):
        _LOG.warning("could not publish pending stub for job %s (%s)", job.id, job.url)


def _publish_to_library(job: Job, delivery: Delivery, upload_bytes: bytes | None, *, pending: bool = False) -> None:
    if not _LIBRARY.exists():
        raise ImportFailure("saving", "The REED library folder is unavailable.")
    material = delivery.package.get("material")
    material_id = material.get("id") if isinstance(material, dict) else None
    if not isinstance(material_id, str) or not material_id:
        raise ImportFailure("saving", "The delivery has no material ID.")
    folder_name = item_folder_name(material_id)
    dest_folder = _LIBRARY / "items" / folder_name
    package_path = dest_folder / PACKAGE_NAME
    if job.error is not None and package_path.is_file():
        return
    if not pending or not package_path.is_file():
        write_item_folder(dest_folder, delivery)
    if not package_path.is_file():
        raise ImportFailure("saving", "The material folder was not saved in the REED library.")
    material_kind = material.get("kind") if isinstance(material, dict) else None
    if job.kind == "import" and material_kind and material_kind != "link":
        stub_id = f"link:{job.url}"
        if stub_id != material_id:
            stub_folder = _LIBRARY / "items" / item_folder_name(stub_id)
            (stub_folder / PACKAGE_NAME).unlink(missing_ok=True)
            if stub_folder.is_dir() and not any(stub_folder.iterdir()):
                stub_folder.rmdir()
    if job.kind == "file" and upload_bytes is not None:
        suffix = Path(job.url).suffix.lower()
        original_dest = _LIBRARY / "originals" / f"{folder_name}{suffix}"
        write_if_changed(original_dest, upload_bytes)
        if not original_dest.is_file() or original_dest.stat().st_size != len(upload_bytes):
            raise ImportFailure("saving", "The original file was not saved in the REED library.")


def _run(job: Job) -> None:
    if job.gone:
        return
    with job._lock:
        job.phase = "running"
    _save(job)

    def report(stage: str, done: int | None, total: int | None) -> None:
        if job.gone:
            raise CancelledError()
        with job._lock:
            job.stage, job.done, job.total = stage, done, total
        _save(job)

    succeeded = False
    try:
        _FILES.mkdir(parents=True, exist_ok=True)
        warnings: list[dict[str, Any]] = []
        if job.kind == "videoFile":
            file = retrying(
                lambda: download_video(job.url, _FILES, report),
                attempts=2,
                pauses=(2.0,),
                exceptions=(OSError, RuntimeError),
            )
        elif job.kind == "narration":
            payload = job.payload or {}
            blocks = [NarrationBlock(int(item["index"]), str(item["text"])) for item in payload.get("blocks") or []]
            result = narrate_blocks(
                str(payload.get("item_id") or job.url),
                str(payload.get("title") or ""),
                blocks,
                _FILES / job.id,
                voice=payload.get("voice"),
                report=report,
            )
            file = result.audio_path
        else:
            upload_bytes = job.upload
            if upload_bytes is None and job.kind == "file" and _upload_file(job).exists():
                upload_bytes = _upload_file(job).read_bytes()
            delivery = import_captions(job.url, job.folders, report) if job.kind == "captions" else _delivery(job, report)
            warnings = list(delivery.package.get("warnings") or [])
            delivery.package["serverJobID"] = job.id
            archive = _FILES / f"{job.id}.tar"
            write_delivery(archive, delivery)
            if job.companion and not job.gone:
                _publish_to_library(job, delivery, upload_bytes)
            file = archive
        with job._lock:
            if not _result_exists(file, job.kind):
                raise ImportFailure("saving", "The prepared file is missing.")
            job.file = file
            job.warnings = warnings
            job.phase = "done"
        succeeded = True
    except CancelledError:
        return
    except (ImportFailure, OSError, ValueError, RuntimeError) as error:
        _LOG.exception("job %s (%s) failed", job.id, job.url)
        default_retry = (
            "retry_narration"
            if job.kind == "narration"
            else ("retry_captions" if job.kind == "captions" else "retry_import")
        )
        described = describe_error(error, job.url, default_retry=default_retry)
        with job._lock:
            job.phase = "failed"
            job.error = described.summary
            job.error_code = described.code
            job.error_detail = described.detail
    finally:
        if not succeeded and job.phase != "failed":
            with job._lock:
                job.phase = "failed"
                if job.error is None:
                    job.error = "Server could not complete the request"
                    job.error_code = "internal_error"
        job.upload = None
        if job.gone:
            _remove_outputs(job)
            _state_file(job).unlink(missing_ok=True)
            _upload_file(job).unlink(missing_ok=True)
        else:
            _save(job)


def _delivery(job: Job, report) -> Delivery:
    if job.kind == "file":
        if job.upload is None:
            raise ImportFailure("saving", "Upload incomplete. Please send the file again.", code="upload_missing")
        data = job.upload
        try:
            return import_file(job.url, data, LIVE, report)
        except (ImportFailure, OSError, ValueError) as failure:
            _LOG.exception("job %s (%s) kept the file as it is", job.id, job.url)
            described = describe_error(failure, job.url)
            with job._lock:
                job.error = described.summary
                job.error_code = described.code
                job.error_detail = described.detail
            return file_delivery(job.url, data)
    try:
        return import_link(job.url, job.folders, LIVE, report)
    except (ImportFailure, OSError, ValueError) as failure:
        _LOG.exception("job %s (%s) kept the link as it is", job.id, job.url)
        described = describe_error(failure, job.url)
        with job._lock:
            job.error = described.summary
            job.error_code = described.code
            job.error_detail = described.detail
        return link_delivery(job.url, link_title(job.url, LIVE), job.folders)
