"""HTTP boundary of the server. Every request needs the bearer token.

    POST /jobs                   {"url", "folders"} -> {"id", ...status}
    POST /jobs/captions          {"url"} -> {"job_id", ...status}
    POST /files?name=            the file's bytes as the body -> a job that makes a material of it by its type
    GET  /jobs/{id}              phase queued | running | done | failed, stage, done, total, error, warnings
    GET  /jobs/{id}/package      the delivery archive (tar) once the job is done
    POST /videos                 {"url"} -> a job that downloads the YouTube video as an mp4
    GET  /jobs/{id}/file         the mp4 once that job is done
    GET  /narration/status       availability and configured model of the local MLX Audio narrator
    POST /narration              {"item_id", "title", "blocks", "voice"} -> {"job_id", ...status}
    GET  /narration/{id}/audio   audio.wav once the narration job is done
    GET  /narration/{id}/timeline timeline.json once the narration job is done
    DELETE /jobs/{id}            the phone stored the result: the file and the job go
"""

from __future__ import annotations

import hmac
import importlib.util
import json
import os
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Any

from fastapi import Depends, FastAPI, Header, HTTPException, Request
from fastapi.responses import FileResponse
from pydantic import BaseModel

import jobs
import narration

MAX_UPLOAD = 500 * 1024 * 1024


class ImportRequest(BaseModel):
    url: str
    folders: list[str] = []


class VideoRequest(BaseModel):
    url: str


class CaptionsRequest(BaseModel):
    url: str
    folders: list[str] = []


class NarrationBlockRequest(BaseModel):
    index: int
    text: str


class NarrationRequest(BaseModel):
    item_id: str
    title: str
    blocks: list[NarrationBlockRequest]
    voice: str | None = None


def require_token(authorization: str | None = Header(default=None)) -> None:
    token = os.environ.get("REED_TOKEN")
    if not token:
        raise HTTPException(503, "REED_TOKEN is not configured")
    if not hmac.compare_digest((authorization or "").encode(), f"Bearer {token}".encode()):
        raise HTTPException(401, "invalid bearer token")


@asynccontextmanager
async def lifespan(_app: FastAPI) -> AsyncIterator[None]:
    jobs.restore()
    yield


app = FastAPI(title="REED server", dependencies=[Depends(require_token)], lifespan=lifespan)


_MODULE_SPECS: tuple[tuple[str, str, tuple[str, ...], bool, str], ...] = (
    ("articles", "Articles", ("trafilatura", "lxml"), True, "Install trafilatura and lxml in the server environment."),
    ("pdf", "PDF", ("pymupdf",), True, "Install pymupdf in the server environment."),
    ("video", "Video", ("yt_dlp",), True, "Install yt-dlp in the server environment."),
    ("narration", "Narration", ("mlx_audio",), False, "Install mlx-audio on Mac to enable audio narration."),
)


def modules_status() -> list[dict[str, Any]]:
    statuses: list[dict[str, Any]] = []
    for module_id, name, imports, required, hint in _MODULE_SPECS:
        missing = [pkg for pkg in imports if importlib.util.find_spec(pkg) is None]
        available = not missing
        reason = None if available else hint
        statuses.append(
            {
                "id": module_id,
                "name": name,
                "available": available,
                "required": required,
                "reason": reason,
            }
        )
    return statuses


@app.get("/health")
def health() -> dict[str, Any]:
    return {
        "status": "ok",
        "modules": modules_status(),
    }


@app.get("/jobs")
def list_all_jobs(active: bool = False, x_reed_device: str | None = Header(None)) -> list[dict[str, Any]]:
    return [job.status() for job in jobs.list_jobs(active_only=active, device=x_reed_device)]


@app.post("/jobs", status_code=202)
def start_job(request: ImportRequest, companion: bool = False, x_reed_device: str | None = Header(None)) -> dict[str, Any]:
    return jobs.submit(request.url, request.folders, companion=companion, device=x_reed_device).status()


@app.post("/jobs/captions", status_code=202)
def start_captions(request: CaptionsRequest, x_reed_device: str | None = Header(None)) -> dict[str, Any]:
    job = jobs.submit(request.url, request.folders, kind="captions", device=x_reed_device)
    return {**job.status(), "job_id": job.id}


@app.post("/files", status_code=202)
async def start_file(request: Request, name: str, companion: bool = False) -> dict[str, Any]:
    chunks: list[bytes] = []
    size = 0
    async for chunk in request.stream():
        size += len(chunk)
        if size > MAX_UPLOAD:
            raise HTTPException(413, "the file is larger than the importer accepts")
        chunks.append(chunk)
    return jobs.submit(
        name, [], kind="file", upload=b"".join(chunks), companion=companion, device=request.headers.get("X-REED-Device")
    ).status()


@app.get("/jobs/{job_id}")
def job_status(job_id: str) -> dict[str, Any]:
    return _job(job_id).status()


@app.get("/jobs/{job_id}/package")
def job_package(job_id: str) -> FileResponse:
    job = _job(job_id)
    if job.phase != "done" or job.kind in {"videoFile", "narration"} or job.file is None:
        raise HTTPException(409, f"job is {job.phase}")
    return FileResponse(job.file, media_type="application/x-tar", filename=job.file.name)


@app.delete("/jobs/{job_id}", status_code=204)
def forget_job(job_id: str) -> None:
    if jobs.forget(job_id) is None:
        raise HTTPException(404, "no such job")


@app.post("/videos", status_code=202)
def start_video(request: VideoRequest, x_reed_device: str | None = Header(None)) -> dict[str, Any]:
    return jobs.submit(request.url, [], kind="videoFile", device=x_reed_device).status()


@app.get("/jobs/{job_id}/file")
def job_file(job_id: str) -> FileResponse:
    job = _job(job_id)
    if job.phase != "done" or job.kind != "videoFile" or job.file is None:
        raise HTTPException(409, f"job is {job.phase}")
    return FileResponse(job.file, media_type="video/mp4", filename=job.file.name)


@app.get("/narration/status")
def narration_status() -> dict[str, Any]:
    return narration.narration_status()


@app.post("/narration", status_code=202)
def start_narration(request: NarrationRequest) -> dict[str, Any]:
    job = jobs.submit_narration(
        request.item_id,
        request.title,
        [block.model_dump() for block in request.blocks],
        request.voice,
    )
    return {**job.status(), "job_id": job.id}


@app.get("/narration/{job_id}/audio")
def narration_audio(job_id: str) -> FileResponse:
    job = _job(job_id)
    if job.phase != "done" or job.kind != "narration" or job.file is None or not job.file.exists():
        raise HTTPException(409, f"job is {job.phase}")
    return FileResponse(job.file, media_type="audio/wav", filename=job.file.name)


@app.get("/narration/{job_id}/timeline")
def narration_timeline(job_id: str) -> dict[str, Any]:
    job = _job(job_id)
    if job.phase != "done" or job.kind != "narration" or job.file is None:
        raise HTTPException(409, f"job is {job.phase}")
    timeline_path = job.file.parent / "timeline.json"
    if not timeline_path.exists():
        raise HTTPException(409, "narration timeline is missing")
    return json.loads(timeline_path.read_text(encoding="utf-8"))


def _job(job_id: str) -> jobs.Job:
    job = jobs.find(job_id)
    if job is None:
        raise HTTPException(404, "no such job")
    return job
