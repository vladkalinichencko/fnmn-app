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
_WORD_SPAN = re.compile(r"\S+")
_SENTENCE_END = frozenset(".!?…")
_CLAUSE_END = frozenset(",;:—–")


@dataclass(frozen=True)
class WordTiming:
    text: str
    start: float
    end: float
    char_start: int | None = None
    char_end: int | None = None


def _word_weight(word: str) -> float:
    base = max(len(word), 1)
    trailing = word[-1] if word else ""
    if trailing in _SENTENCE_END:
        return base + 2.5
    if trailing in _CLAUSE_END:
        return base + 1.2
    return float(base)


def _locate_word_spans(text: str, words: Sequence[WordTiming]) -> list[WordTiming]:
    located: list[WordTiming] = []
    search_from = 0
    lowered_text = text.casefold()
    for word in words:
        char_start = word.char_start
        char_end = word.char_end
        if char_start is None or char_end is None or char_start < 0 or char_end < char_start or char_end > len(text):
            needle = word.text.strip().casefold()
            if needle:
                found = lowered_text.find(needle, search_from)
                if found >= 0:
                    char_start = found
                    char_end = found + len(needle)
                    search_from = char_end
                else:
                    char_start = None
                    char_end = None
            else:
                char_start = None
                char_end = None
        else:
            search_from = max(search_from, char_end)
        located.append(
            WordTiming(
                text=word.text,
                start=word.start,
                end=word.end,
                char_start=char_start,
                char_end=char_end,
            )
        )
    return located


def proportional_word_timings(text: str, duration: float) -> list[WordTiming]:
    safe_duration = max(duration, 0.0)
    matches = list(_WORD_SPAN.finditer(text))
    if not matches:
        return []
    weights = [_word_weight(match.group(0)) for match in matches]
    total_weight = sum(weights) or float(len(matches))
    cursor = 0.0
    timings: list[WordTiming] = []
    last_index = len(matches) - 1
    for index, (match, weight) in enumerate(zip(matches, weights, strict=True)):
        word_end = safe_duration if index == last_index else cursor + safe_duration * (weight / total_weight)
        timings.append(
            WordTiming(
                text=match.group(0),
                start=cursor,
                end=max(word_end, cursor),
                char_start=match.start(),
                char_end=match.end(),
            )
        )
        cursor = max(word_end, cursor)
    return timings


def _normalize_model_words(text: str, duration: float, words: Sequence[WordTiming]) -> list[WordTiming] | None:
    if not words:
        return None
    safe_duration = max(duration, 0.0)
    normalized: list[WordTiming] = []
    previous_end = 0.0
    for word in words:
        stripped = word.text.strip()
        if not stripped:
            continue
        start = min(max(float(word.start), 0.0), safe_duration)
        end = min(max(float(word.end), start), safe_duration)
        if start < previous_end:
            start = previous_end
        if end < start:
            end = start
        normalized.append(
            WordTiming(
                text=word.text,
                start=start,
                end=end,
                char_start=word.char_start,
                char_end=word.char_end,
            )
        )
        previous_end = end
    if not normalized:
        return None
    return _locate_word_spans(text, normalized)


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
    words: tuple[WordTiming, ...] = ()


@dataclass(frozen=True)
class NarrationResult:
    audio_path: Path
    timeline_path: Path
    timeline: dict[str, Any]


class AlignmentPort(Protocol):
    @property
    def name(self) -> str: ...

    def align(
        self,
        text: str,
        duration: float,
        words: Sequence[WordTiming] = (),
    ) -> tuple[list[WordTiming], str]: ...


class ProportionalAligner:
    @property
    def name(self) -> str:
        return "proportional"

    def align(
        self,
        text: str,
        duration: float,
        words: Sequence[WordTiming] = (),
    ) -> tuple[list[WordTiming], str]:
        return proportional_word_timings(text, duration), "proportional"


class ModelOrProportionalAligner:
    @property
    def name(self) -> str:
        return "model"

    def align(
        self,
        text: str,
        duration: float,
        words: Sequence[WordTiming] = (),
    ) -> tuple[list[WordTiming], str]:
        normalized = _normalize_model_words(text, duration, words)
        if normalized is not None:
            return normalized, "model"
        return proportional_word_timings(text, duration), "proportional"


DEFAULT_ALIGNER: AlignmentPort = ModelOrProportionalAligner()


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
    aligner: AlignmentPort | None = None,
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
    word_aligner = aligner or DEFAULT_ALIGNER
    total = len(speakable)
    report("narrating", 0, total)

    sample_rate: int | None = None
    channels: int | None = None
    frame_cursor = 0
    pcm_chunks: list[bytes] = []
    segments: list[dict[str, Any]] = []
    alignment_modes: set[str] = set()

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
        chunk_duration = end_time - start_time
        aligned_words, alignment_mode = word_aligner.align(spoken_text, chunk_duration, chunk.words)
        alignment_modes.add(alignment_mode)
        serialized_words = [
            _serialize_word(word, offset=start_time)
            for word in aligned_words
        ]
        segments.append(
            {
                "piece": piece_index,
                "start": round(start_time, 4),
                "end": round(end_time, 4),
                "text": spoken_text,
                "alignment": alignment_mode,
                "words": serialized_words,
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

    timeline_alignment = _timeline_alignment(alignment_modes)
    timeline: dict[str, Any] = {
        "item_id": item_id,
        "model": engine.model_name,
        "duration": round(frame_cursor / sample_rate, 4),
        "format": "wav",
        "alignment": timeline_alignment,
        "segments": segments,
    }
    incoming_timeline = timeline_path.with_suffix(".incoming")
    incoming_timeline.write_text(json.dumps(timeline, ensure_ascii=False), encoding="utf-8")
    incoming_timeline.replace(timeline_path)
    return NarrationResult(audio_path=audio_path, timeline_path=timeline_path, timeline=timeline)


def _serialize_word(word: WordTiming, *, offset: float) -> dict[str, Any]:
    payload: dict[str, Any] = {
        "text": word.text,
        "start": round(offset + word.start, 4),
        "end": round(offset + word.end, 4),
    }
    if word.char_start is not None and word.char_end is not None:
        payload["char_start"] = word.char_start
        payload["char_end"] = word.char_end
    return payload


def _timeline_alignment(modes: set[str]) -> str:
    if len(modes) == 1:
        return next(iter(modes))
    return "mixed"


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
