import importlib.util
import json
import sys
import types
import unittest
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import mock

import ocr_jobs
import pymupdf


def _load(name: str, filename: str):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(filename))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


run_formula_ocr = _load("run_formula_ocr", "run-formula-ocr.py")
run_footnote_ocr = _load("run_footnote_ocr", "run-footnote-ocr.py")
assemble_book = _load("assemble_book", "assemble-book.py")


class EmptyRunTests(unittest.TestCase):
    def test_no_jobs_writes_the_overrides_and_never_loads_the_model(self):
        with TemporaryDirectory() as folder:
            output = Path(folder) / "out.json"
            ocr_jobs.run(
                [],
                candidates=Path(folder) / "candidates.json",
                output=output,
                raw=Path(folder),
                overrides={"1:2": "kept"},
                model_name="a-model-that-is-not-installed",
                label="Test",
                unit="job",
                key=lambda issue: issue["n"],
                select=lambda page, issue, text: text,
                metrics=lambda issue, result, seconds, value: {},
            )
            self.assertEqual(json.loads(output.read_text(encoding="utf-8")), {"1:2": "kept"})

    def test_rejected_formula_is_persisted_and_skipped_on_rerun(self):
        calls = 0

        def fake_generate(*args, **kwargs):
            nonlocal calls
            calls += 1
            return types.SimpleNamespace(text=r"$$\frac{1}{2$$", generation_tokens=4, finish_reason="stop")

        fake_mlx_vlm = types.ModuleType("mlx_vlm")
        fake_mlx_vlm.load = lambda model_name, trust_remote_code=False: (types.SimpleNamespace(config={}), object())
        fake_mlx_vlm.generate = fake_generate
        fake_prompt_utils = types.ModuleType("mlx_vlm.prompt_utils")
        fake_prompt_utils.apply_chat_template = lambda processor, config, prompt, num_images=1: "prompt"
        fake_tqdm = types.ModuleType("tqdm")
        fake_tqdm.tqdm = lambda iterable, **kwargs: iterable

        with TemporaryDirectory() as folder, mock.patch.dict(
            sys.modules,
            {"mlx_vlm": fake_mlx_vlm, "mlx_vlm.prompt_utils": fake_prompt_utils, "tqdm": fake_tqdm},
        ):
            root = Path(folder)
            raw = root / "formula-ocr"
            raw.mkdir()
            output = root / "formula-overrides.json"
            candidates = root / "book.candidates.json"
            candidates.write_text("[]", encoding="utf-8")
            jobs = [(1, {"equation": 1, "image": "assets/eq.png"})]
            overrides: dict = {}

            ocr_jobs.run(
                jobs,
                candidates=candidates,
                output=output,
                raw=raw,
                overrides=overrides,
                model_name="unused",
                label="Formula OCR",
                unit="formula",
                key=lambda issue: issue["equation"],
                select=lambda page, issue, text: run_formula_ocr.record_formula(overrides, page, issue["equation"], text),
                metrics=lambda issue, result, seconds, value: {"accepted": value is not None},
            )
            persisted = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(persisted, {"1:1": {"status": "rejected", "reason": "unbalanced"}})
            self.assertEqual(calls, 1)

            ocr_jobs.run(
                jobs,
                candidates=candidates,
                output=output,
                raw=raw,
                overrides=persisted,
                model_name="a-model-that-is-not-installed",
                label="Formula OCR",
                unit="formula",
                key=lambda issue: issue["equation"],
                select=lambda page, issue, text: run_formula_ocr.record_formula(persisted, page, issue["equation"], text),
                metrics=lambda issue, result, seconds, value: {"accepted": value is not None},
            )
            self.assertEqual(calls, 1)

    def test_empty_footnote_is_rejected_and_ignored_during_assembly(self):
        overrides: dict = {}
        self.assertIsNone(run_footnote_ocr.record_footnote(overrides, 1, "1", "   \n  "))
        self.assertEqual(overrides["1:1"], {"status": "rejected", "reason": "empty"})
        self.assertIsNone(run_footnote_ocr.record_footnote(overrides, 1, "2", r"\(^{2}\)"))
        self.assertEqual(overrides["1:2"], {"status": "rejected", "reason": "empty"})

        with TemporaryDirectory() as folder:
            root = Path(folder)
            assets = root / "assets"
            assets.mkdir()
            pdf = pymupdf.open()
            page = pdf.new_page(width=600, height=800)
            page.insert_text((72, 120), "Body paragraph mentioning a footnote.", fontsize=10)
            page.insert_text((72, 700), "1 Footnote text with broken math", fontsize=9)
            ocr = [
                {"kind": "text", "bbox": [100, 130, 500, 170], "text": r"Body paragraph mentioning a footnote.\(^{1}\)"},
                {"kind": "equation", "bbox": [100, 220, 400, 260], "text": r"\[x = y\]"},
            ]
            for bad_footnote in ({"1:1": ""}, {"1:1": "   "}, {"1:1": {"status": "rejected", "reason": "empty"}}):
                with mock.patch.object(
                    assemble_book,
                    "footnotes",
                    return_value=[{"number": "1", "indices": [1], "text": "broken\x00glyph", "needs_ocr": True}],
                ):
                    text, _, _ = assemble_book.build_page(
                        page,
                        1,
                        ocr,
                        [],
                        0,
                        assets,
                        Counter(),
                        bad_footnote,
                        {"1:1": {"status": "rejected", "reason": "unbalanced"}},
                    )
                markdown = f"<!-- PDF page 1 -->\n\n{text}\n"
                validation = assemble_book.validate(markdown, root / "book.md", 1, [])
                self.assertEqual(validation["errors"], [])
                self.assertIn("$$", markdown)
                self.assertNotIn("[^p1-1]", markdown)

                with mock.patch.object(
                    assemble_book,
                    "footnotes",
                    return_value=[{"number": "1", "indices": [1], "text": "Plain footnote text.", "needs_ocr": False}],
                ):
                    text, _, _ = assemble_book.build_page(
                        page,
                        1,
                        ocr,
                        [],
                        0,
                        assets,
                        Counter(),
                        bad_footnote,
                        {},
                    )
                markdown = f"<!-- PDF page 1 -->\n\n{text}\n"
                validation = assemble_book.validate(markdown, root / "book.md", 1, [])
                self.assertEqual(validation["errors"], [])
                self.assertIn("[^p1-1]: Plain footnote text.", markdown)
