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
import threading
import uuid
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path

from importer import download_video, import_file, import_link, link_title
from net.retry import retrying
from net.web import LIVE
from package import Delivery, ImportFailure, file_delivery, link_delivery, write_delivery

_LOG = logging.getLogger("uvicorn.error")
_FILES = Path.home() / "Library" / "Application Support" / "REED" / "jobs"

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
    file: Path | None = None
    upload: bytes | None = None
    key: tuple = ()
    gone: bool = False
    _lock: threading.Lock = field(default_factory=threading.Lock, repr=False, compare=False)

    def status(self) -> dict:
        with self._lock:
            return {
                "id": self.id,
                "url": self.url,
                "phase": self.phase,
                "stage": self.stage,
                "done": self.done,
                "total": self.total,
                "error": self.error,
            }


def submit(url: str, folders: list[str], kind: str = "import", upload: bytes | None = None) -> Job:
    """The same ask finds its unfinished job or completed result again."""
    digest = hashlib.sha256(upload).hexdigest() if upload is not None else None
    key = (kind, url, tuple(folders), digest)
    with _LOCK:
        for known in _JOBS.values():
            result_kept = known.phase != "done" or (known.file is not None and known.file.exists())
            if known.key == key and known.error is None and known.phase != "failed" and result_kept:
                return known
        job = Job(uuid.uuid4().hex, url, folders, kind, upload=upload, key=key)
        _JOBS[job.id] = job
    _save(job)
    _POOL.submit(_run, job)
    return job


def restore() -> None:
    folder = _FILES / "state"
    restored: list[Job] = []
    for state in sorted(folder.glob("*.json")) if folder.exists() else []:
        try:
            saved = json.loads(state.read_text(encoding="utf-8"))
            upload_path = state.with_suffix(".upload")
            upload = upload_path.read_bytes() if upload_path.exists() else None
            file = Path(saved["file"]) if saved.get("file") else None
            if file is not None and not file.exists():
                file = None
            phase = saved["phase"]
            if phase == "running" or (phase == "done" and file is None):
                phase = "queued"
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
                file=file,
                upload=upload,
                key=(saved["kind"], saved["url"], tuple(saved["folders"]), saved["digest"]),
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


def forget(job_id: str) -> Job | None:
    with _LOCK:
        job = _JOBS.pop(job_id, None)
    if job is not None:
        job.gone = True
        if job.file is not None:
            job.file.unlink(missing_ok=True)
        _state_file(job).unlink(missing_ok=True)
        _upload_file(job).unlink(missing_ok=True)
    return job


def _state_file(job: Job) -> Path:
    return _FILES / "state" / f"{job.id}.json"


def _upload_file(job: Job) -> Path:
    return _state_file(job).with_suffix(".upload")


def _save(job: Job) -> None:
    if job.gone:
        return
    with job._lock:
        saved = {
            "id": job.id,
            "url": job.url,
            "folders": job.folders,
            "kind": job.kind,
            "phase": job.phase,
            "stage": job.stage,
            "done": job.done,
            "total": job.total,
            "error": job.error,
            "file": str(job.file) if job.file is not None else None,
            "digest": job.key[3] if len(job.key) == 4 else None,
        }
        upload = job.upload
    state = _state_file(job)
    state.parent.mkdir(parents=True, exist_ok=True)
    incoming = state.with_suffix(".incoming")
    incoming.write_text(json.dumps(saved), encoding="utf-8")
    incoming.replace(state)
    upload_path = _upload_file(job)
    if upload is not None and not upload_path.exists():
        upload_path.write_bytes(upload)
    elif upload is None:
        upload_path.unlink(missing_ok=True)


def _run(job: Job) -> None:
    with job._lock:
        job.phase = "running"
    _save(job)

    def report(stage: str, done: int | None, total: int | None) -> None:
        with job._lock:
            job.stage, job.done, job.total = stage, done, total
        _save(job)

    succeeded = False
    try:
        _FILES.mkdir(parents=True, exist_ok=True)
        if job.kind == "videoFile":
            file = retrying(
                lambda: download_video(job.url, _FILES, report),
                attempts=2,
                pauses=(2.0,),
                exceptions=(OSError, RuntimeError),
            )
        else:
            archive = _FILES / f"{job.id}.tar"
            write_delivery(archive, _delivery(job, report))
            file = archive
        with job._lock:
            job.file = file
            job.phase = "done"
        succeeded = True
    except (ImportFailure, OSError, ValueError, RuntimeError) as error:
        _LOG.exception("job %s (%s) failed", job.id, job.url)
        with job._lock:
            job.phase, job.error = "failed", str(error)
    finally:
        if not succeeded and job.phase != "failed":
            with job._lock:
                job.phase = "failed"
                if job.error is None:
                    job.error = "internal server error"
        job.upload = None
        if job.gone:
            if job.file is not None:
                job.file.unlink(missing_ok=True)
            _state_file(job).unlink(missing_ok=True)
            _upload_file(job).unlink(missing_ok=True)
        else:
            _save(job)


def _delivery(job: Job, report) -> Delivery:
    if job.kind == "file":
        data, job.upload = job.upload or b"", None
        try:
            return import_file(job.url, data, LIVE, report)
        except (ImportFailure, OSError, ValueError) as failure:
            _LOG.exception("job %s (%s) kept the file as it is", job.id, job.url)
            with job._lock:
                job.error = str(failure)
            return file_delivery(job.url, data)
    try:
        return import_link(job.url, job.folders, LIVE, report)
    except (ImportFailure, OSError, ValueError) as failure:
        _LOG.exception("job %s (%s) kept the link as it is", job.id, job.url)
        with job._lock:
            job.error = str(failure)
        return link_delivery(job.url, link_title(job.url, LIVE), job.folders)
