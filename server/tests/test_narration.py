import io
import itertools
import os
import tempfile
import time
import unittest
import wave
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import numpy as np
from fastapi.testclient import TestClient

import jobs
import narration
from narration import (
    DEFAULT_TTS_MODEL,
    MlxAudioNarrator,
    NarrationBlock,
    SynthesizedAudio,
    WordTiming,
    narrate_blocks,
    narration_status,
    prepare_spoken_text,
    proportional_word_timings,
)
from package import ImportFailure
from service import app


class FakeNarrator:
    def __init__(
        self,
        sample_rate: int = 24000,
        seconds_per_block: float = 0.5,
        model: str = "fake-tts",
        words_by_text: dict[str, tuple[WordTiming, ...]] | None = None,
    ):
        self._sample_rate = sample_rate
        self._seconds_per_block = seconds_per_block
        self._model = model
        self._words_by_text = words_by_text or {}
        self.calls: list[tuple[str, str | None]] = []

    @property
    def model_name(self) -> str:
        return self._model

    def synthesize(self, text: str, voice: str | None = None) -> SynthesizedAudio:
        self.calls.append((text, voice))
        frame_count = round(self._sample_rate * self._seconds_per_block)
        pcm16 = b"\x10\x00" * frame_count
        return SynthesizedAudio(
            pcm16=pcm16,
            sample_rate=self._sample_rate,
            channels=1,
            words=self._words_by_text.get(text, ()),
        )


class CustomAligner:
    @property
    def name(self) -> str:
        return "custom-forced"

    def align(
        self,
        text: str,
        duration: float,
        words=(),
    ) -> tuple[list[WordTiming], str]:
        return [WordTiming(text=text, start=0.0, end=duration, char_start=0, char_end=len(text))], "model"


class NarrationTextTests(unittest.TestCase):
    def test_prepare_spoken_text_strips_markdown_and_keeps_readable_prose(self):
        block = "## Intro\n\nRead **bold**, *italic*, [the paper](https://example.com), and `code_fn()`[^1]."
        self.assertEqual(prepare_spoken_text(block), "Intro Read bold, italic, the paper, and code_fn().")

    def test_prepare_spoken_text_skips_pure_code_and_pure_image_blocks(self):
        self.assertEqual(prepare_spoken_text("```python\nx = 1\n```"), "")
        self.assertEqual(prepare_spoken_text("```reed-video\nassets/clip.mp4\n```"), "")
        self.assertEqual(prepare_spoken_text("![Diagram](assets/fig.png)"), "")
        self.assertEqual(prepare_spoken_text("[![Logo](assets/logo.png)](https://example.com)"), "")
        self.assertEqual(prepare_spoken_text("---"), "")

    def test_prepare_spoken_text_handles_display_and_inline_latex(self):
        self.assertEqual(prepare_spoken_text("$$\nE = mc^2\n$$"), "Formula.")
        self.assertEqual(prepare_spoken_text(r"\[a^2 + b^2 = c^2\]"), "Formula.")
        mixed = "Consider\n$$\nE = mc^2\n$$\nwhere $x > 0$ and $\\text{loss} = 1$."
        self.assertEqual(prepare_spoken_text(mixed), "Consider formula where x > 0 and loss = 1.")


class NarrationAssemblyTests(unittest.TestCase):
    def test_narrate_blocks_concatenates_wav_with_pauses_and_exact_piece_indices(self):
        blocks = [
            NarrationBlock(0, "# First Heading"),
            NarrationBlock(1, "![Figure](assets/fig.png)"),
            NarrationBlock(2, "```python\nprint('skip')\n```"),
            NarrationBlock(3, "Second **spoken** paragraph."),
        ]
        narrator = FakeNarrator(sample_rate=16000, seconds_per_block=0.5, model="test-model")
        progress: list[tuple[str, int | None, int | None]] = []

        with tempfile.TemporaryDirectory() as folder:
            result = narrate_blocks(
                "article:abc",
                "Title",
                blocks,
                Path(folder),
                voice="warm",
                narrator=narrator,
                report=lambda stage, done, total: progress.append((stage, done, total)),
                pause_seconds=0.25,
            )
            self.assertTrue(result.audio_path.exists())
            self.assertTrue(result.timeline_path.exists())
            with wave.open(str(result.audio_path), "rb") as wav_file:
                self.assertEqual(wav_file.getnchannels(), 1)
                self.assertEqual(wav_file.getsampwidth(), 2)
                self.assertEqual(wav_file.getframerate(), 16000)
                self.assertEqual(wav_file.getnframes(), int(16000 * 1.25))

        self.assertEqual(progress, [("narrating", 0, 2), ("narrating", 1, 2), ("narrating", 2, 2)])
        self.assertEqual(narrator.calls, [("First Heading", "warm"), ("Second spoken paragraph.", "warm")])
        self.assertEqual(result.timeline["item_id"], "article:abc")
        self.assertEqual(result.timeline["model"], "test-model")
        self.assertEqual(result.timeline["duration"], 1.25)
        self.assertEqual(result.timeline["format"], "wav")
        self.assertEqual(result.timeline["alignment"], "proportional")
        segments = result.timeline["segments"]
        self.assertEqual(len(segments), 2)
        self.assertEqual(
            (segments[0]["piece"], segments[0]["start"], segments[0]["end"], segments[0]["text"], segments[0]["alignment"]),
            (0, 0.0, 0.5, "First Heading", "proportional"),
        )
        self.assertEqual([word["text"] for word in segments[0]["words"]], ["First", "Heading"])
        self.assertEqual(segments[0]["words"][0]["start"], 0.0)
        self.assertEqual(segments[0]["words"][-1]["end"], 0.5)
        self.assertEqual(
            (segments[1]["piece"], segments[1]["start"], segments[1]["end"], segments[1]["text"], segments[1]["alignment"]),
            (3, 0.75, 1.25, "Second spoken paragraph.", "proportional"),
        )
        self.assertEqual([word["text"] for word in segments[1]["words"]], ["Second", "spoken", "paragraph."])
        self.assertEqual(segments[1]["words"][0]["start"], 0.75)
        self.assertEqual(segments[1]["words"][-1]["end"], 1.25)

    def test_narrate_blocks_uses_model_word_timestamps_and_reports_mixed_alignment(self):
        blocks = [
            NarrationBlock(0, "Hello world"),
            NarrationBlock(1, "Fallback block"),
        ]
        narrator = FakeNarrator(
            sample_rate=16000,
            seconds_per_block=1.0,
            model="aligned-model",
            words_by_text={
                "Hello world": (
                    WordTiming(text="Hello", start=-0.2, end=0.4),
                    WordTiming(text="world", start=0.35, end=1.4),
                )
            },
        )
        with tempfile.TemporaryDirectory() as folder:
            result = narrate_blocks(
                "article:aligned",
                "Title",
                blocks,
                Path(folder),
                narrator=narrator,
                pause_seconds=0.25,
            )
        self.assertEqual(result.timeline["alignment"], "mixed")
        first_segment = result.timeline["segments"][0]
        second_segment = result.timeline["segments"][1]
        self.assertEqual(first_segment["alignment"], "model")
        self.assertEqual(
            first_segment["words"],
            [
                {"text": "Hello", "start": 0.0, "end": 0.4, "char_start": 0, "char_end": 5},
                {"text": "world", "start": 0.4, "end": 1.0, "char_start": 6, "char_end": 11},
            ],
        )
        self.assertEqual(second_segment["alignment"], "proportional")
        self.assertEqual(second_segment["words"][0]["start"], 1.25)
        self.assertEqual(second_segment["words"][-1]["end"], 2.25)

    def test_narrate_blocks_accepts_custom_alignment_adapter(self):
        blocks = [NarrationBlock(2, "Plugged alignment")]
        with tempfile.TemporaryDirectory() as folder:
            result = narrate_blocks(
                "article:custom-align",
                "Title",
                blocks,
                Path(folder),
                narrator=FakeNarrator(sample_rate=16000, seconds_per_block=0.5),
                aligner=CustomAligner(),
            )
        self.assertEqual(result.timeline["alignment"], "model")
        self.assertEqual(
            result.timeline["segments"][0]["words"],
            [{"text": "Plugged alignment", "start": 0.0, "end": 0.5, "char_start": 0, "char_end": 17}],
        )

    def test_proportional_word_timings_are_monotonic_and_cover_duration(self):
        words = proportional_word_timings("Wait, really? Yes!", 2.0)
        self.assertEqual([word.text for word in words], ["Wait,", "really?", "Yes!"])
        self.assertEqual(words[0].start, 0.0)
        self.assertAlmostEqual(words[-1].end, 2.0)
        for previous, current in itertools.pairwise(words):
            self.assertLessEqual(previous.end, current.start + 1e-9)
        self.assertEqual(proportional_word_timings("   ", 2.0), [])

    def test_narrate_blocks_fails_explicitly_when_nothing_is_speakable(self):
        blocks = [NarrationBlock(0, "![Only image](assets/a.png)")]
        with tempfile.TemporaryDirectory() as folder, self.assertRaises(ImportFailure) as caught:
            narrate_blocks("article:empty", "Empty", blocks, Path(folder), narrator=FakeNarrator())
        self.assertEqual(caught.exception.phase, "narrating")
        self.assertEqual(caught.exception.code, "narration_empty")


class MlxAudioBackendTests(unittest.TestCase):
    def test_status_reports_unavailable_when_mlx_audio_is_missing_and_honors_env_model(self):
        with (
            patch("narration.importlib.util.find_spec", return_value=None),
            patch.dict(os.environ, {"REED_TTS_MODEL": "mlx-community/custom-tts"}),
        ):
            status = narration_status()
        self.assertEqual(status["available"], False)
        self.assertEqual(status["model"], "mlx-community/custom-tts")
        self.assertEqual(status["backend"], "mlx-audio")
        self.assertIn("uv pip install mlx-audio", status["reason"])

    def test_default_model_matches_qwen3_tts(self):
        with (
            patch("narration.importlib.util.find_spec", return_value=object()),
            patch.dict(os.environ, {}, clear=False),
        ):
            os.environ.pop("REED_TTS_MODEL", None)
            status = narration_status()
        self.assertEqual(
            status,
            {
                "available": True,
                "model": DEFAULT_TTS_MODEL,
                "backend": "mlx-audio",
                "reason": None,
            },
        )

    def test_missing_mlx_audio_fails_explicitly_with_install_hint(self):
        narrator = MlxAudioNarrator()
        with (
            patch("narration.importlib.util.find_spec", return_value=None),
            self.assertRaises(ImportFailure) as caught,
        ):
            narrator.synthesize("Hello world")
        self.assertEqual(caught.exception.phase, "narrating")
        self.assertEqual(caught.exception.code, "narration_unavailable")
        self.assertEqual(caught.exception.reason, "Audio narration model is not installed on Mac")
        self.assertIn("uv pip install mlx-audio", caught.exception.detail or "")
        self.assertEqual(caught.exception.retry_action, "retry_narration")

    def test_mlx_narrator_loads_once_and_converts_float_samples_to_pcm16(self):
        loaded: list[str] = []

        class FakeModel:
            sample_rate = 24000

            def generate(self, text: str, voice: str | None = None):
                yield SimpleNamespace(audio=np.array([0.0, 0.5, -0.5, 1.5], dtype=np.float32), sample_rate=24000)

        def fake_load_model(model_name: str):
            loaded.append(model_name)
            return FakeModel()

        fake_module = SimpleNamespace(load_model=fake_load_model)
        narrator = MlxAudioNarrator(model="mlx-community/test-model")
        with (
            patch("narration.importlib.util.find_spec", return_value=object()),
            patch("narration.importlib.import_module", return_value=fake_module),
        ):
            first = narrator.synthesize("First")
            second = narrator.synthesize("Second", voice="nova")
        self.assertEqual(loaded, ["mlx-community/test-model"])
        self.assertEqual(first.sample_rate, 24000)
        self.assertEqual(len(first.pcm16), 8)
        self.assertEqual(len(second.pcm16), 8)


class NarrationServiceTests(unittest.TestCase):
    def setUp(self):
        patcher = patch.dict(os.environ, {"REED_TOKEN": "test-token"})
        patcher.start()
        self.addCleanup(patcher.stop)
        self.client = TestClient(app, headers={"Authorization": "Bearer test-token"})

    def test_narration_routes_require_bearer_auth(self):
        anonymous = TestClient(app)
        self.assertEqual(anonymous.get("/narration/status").status_code, 401)
        self.assertEqual(
            anonymous.post("/narration", json={"item_id": "a", "title": "T", "blocks": []}).status_code,
            401,
        )

    def test_narration_status_route_returns_backend_info(self):
        with patch("narration.importlib.util.find_spec", return_value=None):
            response = self.client.get("/narration/status")
        self.assertEqual(response.status_code, 200)
        body = response.json()
        self.assertEqual(body["backend"], "mlx-audio")
        self.assertEqual(body["available"], False)
        self.assertEqual(body["model"], DEFAULT_TTS_MODEL)

    def test_post_narration_runs_job_and_serves_audio_and_timeline(self):
        fake = FakeNarrator(sample_rate=16000, seconds_per_block=0.25, model="fake-qwen")
        request_body = {
            "item_id": "article:narration-1",
            "title": "Demo Article",
            "blocks": [
                {"index": 0, "text": "# Title"},
                {"index": 1, "text": "![Skip me](assets/pic.png)"},
                {"index": 2, "text": "Read **aloud**."},
            ],
            "voice": "default",
        }
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch.object(narration, "DEFAULT_NARRATOR", fake),
        ):
            started = self.client.post("/narration", json=request_body)
            self.assertEqual(started.status_code, 202)
            job_id = started.json()["job_id"]
            self.assertEqual(started.json()["id"], job_id)

            while (status := self.client.get(f"/jobs/{job_id}").json())["phase"] in ("queued", "running"):
                time.sleep(0.02)

            self.assertEqual(status["phase"], "done")
            self.assertEqual((status["kind"], status["folders"]), ("narration", []))
            self.assertEqual((status["stage"], status["done"], status["total"]), ("narrating", 2, 2))
            self.assertEqual(self.client.get(f"/jobs/{job_id}/package").status_code, 409)

            audio_response = self.client.get(f"/narration/{job_id}/audio")
            self.assertEqual(audio_response.status_code, 200)
            self.assertEqual(audio_response.headers["content-type"], "audio/wav")
            with wave.open(io.BytesIO(audio_response.content), "rb") as wav_file:
                self.assertEqual(wav_file.getframerate(), 16000)
                self.assertEqual(wav_file.getnframes(), int(16000 * 0.75))

            timeline_response = self.client.get(f"/narration/{job_id}/timeline")
            self.assertEqual(timeline_response.status_code, 200)
            timeline = timeline_response.json()
            self.assertEqual(timeline["item_id"], "article:narration-1")
            self.assertEqual(timeline["model"], "fake-qwen")
            self.assertEqual(timeline["format"], "wav")
            self.assertEqual(timeline["duration"], 0.75)
            self.assertEqual(timeline["alignment"], "proportional")
            self.assertEqual(len(timeline["segments"]), 2)
            self.assertEqual(
                (timeline["segments"][0]["piece"], timeline["segments"][0]["start"], timeline["segments"][0]["end"], timeline["segments"][0]["text"]),
                (0, 0.0, 0.25, "Title"),
            )
            self.assertEqual(
                (timeline["segments"][1]["piece"], timeline["segments"][1]["start"], timeline["segments"][1]["end"], timeline["segments"][1]["text"]),
                (2, 0.5, 0.75, "Read aloud."),
            )
            self.assertEqual([word["text"] for word in timeline["segments"][1]["words"]], ["Read", "aloud."])

            job_dir = Path(folder) / job_id
            self.assertTrue((job_dir / "audio.wav").exists())
            self.assertTrue((job_dir / "timeline.json").exists())
            self.assertEqual(self.client.delete(f"/jobs/{job_id}").status_code, 204)
            self.assertFalse(job_dir.exists())

    def test_post_narration_reports_explicit_failure_when_mlx_audio_is_missing(self):
        request_body = {
            "item_id": "article:missing-mlx",
            "title": "Demo",
            "blocks": [{"index": 0, "text": "Speak this sentence."}],
        }
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch("narration.importlib.util.find_spec", return_value=None),
        ):
            started = self.client.post("/narration", json=request_body)
            self.assertEqual(started.status_code, 202)
            job_id = started.json()["job_id"]
            while (status := self.client.get(f"/jobs/{job_id}").json())["phase"] in ("queued", "running"):
                time.sleep(0.02)

        self.assertEqual(status["phase"], "failed")
        self.assertEqual(status["error"], "Audio narration model is not installed on Mac")
        self.assertEqual(status["error_code"], "narration_unavailable")
        self.assertIn("uv pip install mlx-audio", status["error_detail"])


if __name__ == "__main__":
    unittest.main()
