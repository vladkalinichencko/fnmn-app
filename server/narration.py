"""Server-side audio narration pipeline using MLX Audio on Apple Silicon.

Prepares clean spoken text from article blocks, synthesizes speech through a
pluggable NarratorPort (defaulting to lazy-loaded mlx-audio with Qwen3-TTS),
concatenates WAV frames with natural inter-block pauses, and writes durable
`audio.wav` and `timeline.json` outputs alongside exact piece indices.
"""

from __future__ import annotations

import importlib
import importlib.util
import json
import os
import re
import threading
import wave
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol

from package import ImportFailure, Report

DEFAULT_TTS_MODEL = "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16"
DEFAULT_PAUSE_SECONDS = 0.25
DEFAULT_SAMPLE_RATE = 24000
_INSTALL_HINT = "Install mlx-audio on Mac: uv pip install mlx-audio"

_FENCED_CODE = re.compile(r"(?:```|~~~).*?(?:```|~~~)", re.DOTALL)
_LINKED_IMAGE = re.compile(r"\[!\[[^\]]*\]\([^)]*\)\]\([^)]*\)")
_IMAGE = re.compile(r"!\[[^\]]*\]\([^)]*\)")
_DISPLAY_MATH = re.compile(r"\$\$.*?\$\$|\\\[.*?\\\]", re.DOTALL)
_INLINE_MATH = re.compile(r"(?<!\\)\$[^$\n]+?\$|\\\(.+?\\\)", re.DOTALL)
_HTML_TAG = re.compile(r"<[^>]+>")
_FOOTNOTE_DEF = re.compile(r"^\[\^[^\]]+\]:\s*", re.MULTILINE)
_FOOTNOTE_REF = re.compile(r"\[\^[^\]]+\]")
_HEADING = re.compile(r"^#{1,6}[ \t]+", re.MULTILINE)
_BLOCKQUOTE = re.compile(r"^[ \t]*>[ \t]?", re.MULTILINE)
_LIST_BULLET = re.compile(r"^[ \t]*[-*+][ \t]+", re.MULTILINE)
_LINK = re.compile(r"\[([^\]]+)\]\([^)]*\)")
_INLINE_CODE = re.compile(r"`([^`\n]+)`")
_BOLD_STAR = re.compile(r"\*\*(.+?)\*\*")
_BOLD_UNDER = re.compile(r"(?<!\w)__(.+?)__(?!\w)")
_ITALIC_STAR = re.compile(r"\*(.+?)\*")
_ITALIC_UNDER = re.compile(r"(?<!\w)_([^_\n]+)_(?!\w)")
_STRIKE = re.compile(r"~~(.+?)~~")
_TEX_TEXT = re.compile(r"\\(?:text|mathrm|mathbf|mathit|operatorname)\{([^}]*)\}")
_TEX_COMMAND = re.compile(r"\\[A-Za-z]+")
_HAS_ALNUM = re.compile(r"[^\W_]", re.UNICODE)


def configured_model() -> str:
    return os.environ.get("REED_TTS_MODEL", "").strip() or DEFAULT_TTS_MODEL


def narration_status() -> dict[str, Any]:
    model = configured_model()
    available = importlib.util.find_spec("mlx_audio") is not None
    reason = None if available else f"mlx-audio is not installed on Mac. {_INSTALL_HINT}"
    return {
        "available": available,
        "model": model,
        "backend": "mlx-audio",
        "reason": reason,
    }


@dataclass(frozen=True)
class NarrationBlock:
    index: int
    text: str


@dataclass(frozen=True)
class SynthesizedAudio:
    pcm16: bytes
    sample_rate: int
    channels: int = 1


@dataclass(frozen=True)
class NarrationResult:
    audio_path: Path
    timeline_path: Path
    timeline: dict[str, Any]


class NarratorPort(Protocol):
    @property
    def model_name(self) -> str: ...

    def synthesize(self, text: str, voice: str | None = None) -> SynthesizedAudio: ...


class MlxAudioNarrator:
    def __init__(self, model: str | None = None) -> None:
        self._explicit_model = model
        self._lock = threading.Lock()
        self._loaded_model: Any = None
        self._loaded_name: str | None = None

    @property
    def model_name(self) -> str:
        return self._explicit_model or configured_model()

    def _ensure_model(self) -> Any:
        target = self.model_name
        with self._lock:
            if self._loaded_model is not None and self._loaded_name == target:
                return self._loaded_model
            if importlib.util.find_spec("mlx_audio") is None:
                raise ImportFailure(
                    "narrating",
                    "Audio narration model is not installed on Mac",
                    code="narration_unavailable",
                    detail=_INSTALL_HINT,
                    retry_action="retry_narration",
                )
            try:
                tts_utils = importlib.import_module("mlx_audio.tts.utils")
                load_model = tts_utils.load_model
                model = load_model(target)
            except (ImportError, AttributeError, OSError, RuntimeError, ValueError, TypeError) as error:
                raise ImportFailure(
                    "narrating",
                    "Audio narration model could not be loaded",
                    code="narration_unavailable",
                    detail=f"{target}: {error}",
                    retry_action="retry_narration",
                ) from error
            self._loaded_model = model
            self._loaded_name = target
            return model

    def synthesize(self, text: str, voice: str | None = None) -> SynthesizedAudio:
        model = self._ensure_model()
        try:
            kwargs: dict[str, Any] = {"text": text}
            if voice:
                kwargs["voice"] = voice
            results = model.generate(**kwargs)
            return _collect_mlx_audio(results, model)
        except ImportFailure:
            raise
        except (ImportError, OSError, RuntimeError, ValueError, TypeError) as error:
            raise ImportFailure(
                "narrating",
                "Audio narration synthesis failed",
                code="narration_failed",
                detail=str(error),
                retry_action="retry_narration",
            ) from error


def _collect_mlx_audio(results: Any, model: Any) -> SynthesizedAudio:
    import numpy as np

    default_rate = int(getattr(model, "sample_rate", DEFAULT_SAMPLE_RATE) or DEFAULT_SAMPLE_RATE)
    sample_rate = default_rate
    arrays: list[Any] = []
    items: Iterable[Any] = results if isinstance(results, Iterable) and not hasattr(results, "shape") else (results,)
    for item in items:
        chunk_audio = getattr(item, "audio", item)
        chunk_rate = getattr(item, "sample_rate", None)
        if chunk_rate:
            sample_rate = int(chunk_rate)
        if chunk_audio is None:
            continue
        samples = np.asarray(chunk_audio, dtype=np.float32).reshape(-1)
        if samples.size > 0:
            arrays.append(samples)
    if not arrays:
        raise ImportFailure(
            "narrating",
            "Audio narration produced no audio",
            code="narration_failed",
            detail="mlx-audio returned zero audio frames",
            retry_action="retry_narration",
        )
    merged = np.concatenate(arrays)
    clipped = np.clip(merged, -1.0, 1.0)
    pcm16 = (clipped * 32767.0).astype("<i2").tobytes()
    return SynthesizedAudio(pcm16=pcm16, sample_rate=sample_rate, channels=1)


DEFAULT_NARRATOR: NarratorPort = MlxAudioNarrator()


def prepare_spoken_text(block_text: str) -> str:
    text = _FENCED_CODE.sub(" ", block_text)
    text = _LINKED_IMAGE.sub(" ", text)
    text = _IMAGE.sub(" ", text)
    text = _HTML_TAG.sub(" ", text)

    had_display_math = bool(_DISPLAY_MATH.search(text))
    without_display = _DISPLAY_MATH.sub(" ", text)
    has_other_text = bool(_HAS_ALNUM.search(_strip_markdown_syntax(without_display)))
    if had_display_math and not has_other_text:
        return "Formula."

    text = _DISPLAY_MATH.sub(" formula ", text)
    text = _INLINE_MATH.sub(_clean_inline_math, text)
    text = _strip_markdown_syntax(text)
    cleaned = " ".join(text.split())
    if not _HAS_ALNUM.search(cleaned):
        return ""
    return cleaned


def _clean_inline_math(match: re.Match[str]) -> str:
    raw = match.group(0)
    if raw.startswith("$") and raw.endswith("$"):
        inner = raw[1:-1]
    elif raw.startswith(r"\(") and raw.endswith(r"\)"):
        inner = raw[2:-2]
    else:
        inner = raw
    inner = _TEX_TEXT.sub(r"\1", inner)
    inner = _TEX_COMMAND.sub(" ", inner)
    inner = inner.replace("{", " ").replace("}", " ")
    return " ".join(inner.split())


def _strip_markdown_syntax(text: str) -> str:
    text = _FOOTNOTE_DEF.sub("", text)
    text = _FOOTNOTE_REF.sub("", text)
    text = _HEADING.sub("", text)
    text = _BLOCKQUOTE.sub("", text)
    text = _LIST_BULLET.sub("", text)
    text = _LINK.sub(r"\1", text)
    text = _INLINE_CODE.sub(r"\1", text)
    text = _BOLD_STAR.sub(r"\1", text)
    text = _BOLD_UNDER.sub(r"\1", text)
    text = _ITALIC_STAR.sub(r"\1", text)
    text = _ITALIC_UNDER.sub(r"\1", text)
    text = _STRIKE.sub(r"\1", text)
    return text.replace("\\", "")


def narrate_blocks(
    item_id: str,
    title: str,
    blocks: Sequence[NarrationBlock],
    output_dir: Path,
    *,
    voice: str | None = None,
    narrator: NarratorPort | None = None,
    report: Report = lambda *_: None,
    pause_seconds: float = DEFAULT_PAUSE_SECONDS,
) -> NarrationResult:
    speakable: list[tuple[int, str]] = []
    for block in blocks:
        spoken = prepare_spoken_text(block.text)
        if spoken:
            speakable.append((block.index, spoken))
    if not speakable:
        raise ImportFailure(
            "narrating",
            "Nothing readable to narrate",
            code="narration_empty",
            detail=f"{item_id} ({title}) had no speakable text blocks",
            retry_action=None,
        )

    engine = narrator or DEFAULT_NARRATOR
    total = len(speakable)
    report("narrating", 0, total)

    sample_rate: int | None = None
    channels: int | None = None
    frame_cursor = 0
    pcm_chunks: list[bytes] = []
    segments: list[dict[str, Any]] = []

    for done, (piece_index, spoken_text) in enumerate(speakable, 1):
        chunk = engine.synthesize(spoken_text, voice=voice)
        frame_width = 2 * chunk.channels
        if chunk.sample_rate <= 0 or chunk.channels <= 0:
            raise ImportFailure(
                "narrating",
                "Audio narration produced invalid audio format",
                code="narration_failed",
                detail=f"invalid format sample_rate={chunk.sample_rate}, channels={chunk.channels}",
                retry_action="retry_narration",
            )
        if not chunk.pcm16 or len(chunk.pcm16) % frame_width != 0:
            raise ImportFailure(
                "narrating",
                "Audio narration produced invalid audio frames",
                code="narration_failed",
                detail=f"block {piece_index} produced {len(chunk.pcm16)} bytes for frame width {frame_width}",
                retry_action="retry_narration",
            )
        if sample_rate is None:
            sample_rate = chunk.sample_rate
            channels = chunk.channels
        elif chunk.sample_rate != sample_rate or chunk.channels != channels:
            raise ImportFailure(
                "narrating",
                "Audio narration returned inconsistent audio formats",
                code="narration_failed",
                detail=f"expected {sample_rate}Hz/{channels}ch, got {chunk.sample_rate}Hz/{chunk.channels}ch",
                retry_action="retry_narration",
            )

        chunk_frames = len(chunk.pcm16) // frame_width
        start_time = frame_cursor / sample_rate
        end_time = (frame_cursor + chunk_frames) / sample_rate
        segments.append(
            {
                "piece": piece_index,
                "start": round(start_time, 4),
                "end": round(end_time, 4),
                "text": spoken_text,
            }
        )
        pcm_chunks.append(chunk.pcm16)
        frame_cursor += chunk_frames

        if done < total and pause_seconds > 0:
            pause_frames = round(sample_rate * pause_seconds)
            if pause_frames > 0:
                pcm_chunks.append(b"\x00" * (pause_frames * frame_width))
                frame_cursor += pause_frames

        report("narrating", done, total)

    assert sample_rate is not None and channels is not None
    output_dir.mkdir(parents=True, exist_ok=True)
    audio_path = output_dir / "audio.wav"
    timeline_path = output_dir / "timeline.json"
    _write_wav(audio_path, b"".join(pcm_chunks), sample_rate, channels)

    timeline: dict[str, Any] = {
        "item_id": item_id,
        "model": engine.model_name,
        "duration": round(frame_cursor / sample_rate, 4),
        "format": "wav",
        "segments": segments,
    }
    incoming_timeline = timeline_path.with_suffix(".incoming")
    incoming_timeline.write_text(json.dumps(timeline, ensure_ascii=False), encoding="utf-8")
    incoming_timeline.replace(timeline_path)
    return NarrationResult(audio_path=audio_path, timeline_path=timeline_path, timeline=timeline)


def _write_wav(path: Path, pcm16: bytes, sample_rate: int, channels: int) -> None:
    incoming = path.with_suffix(".incoming")
    try:
        with wave.open(str(incoming), "wb") as wav_file:
            wav_file.setnchannels(channels)
            wav_file.setsampwidth(2)
            wav_file.setframerate(sample_rate)
            wav_file.writeframes(pcm16)
        incoming.replace(path)
    except (OSError, wave.Error):
        incoming.unlink(missing_ok=True)
        raise
