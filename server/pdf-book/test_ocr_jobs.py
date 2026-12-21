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
export_app_book = _load("export_app_book", "export-app-book.py")


class EmptyRunTests(unittest.TestCase):
    def test_page_break_after_contents_does_not_join_entries_or_footer(self):
        for left, right in [
            ("3.1 Why Probability? 54", "3.2 Random Variables ..... 56"),
            ("8.5 Extensions 243", "8.6 Conclusion 245"),
            ("Bibliography 613\nIndex 620", "Copyright notice"),
        ]:
            self.assertEqual(export_app_book.join_pages(left, right), left + "\n\n" + right)
        self.assertEqual(export_app_book.join_pages("We use 3", "samples"), "We use 3 samples")

    def test_export_import_keeps_the_callers_search_path(self):
        before = sys.path.copy()
        _load("export_app_book", "export-app-book.py")
        self.assertEqual(sys.path, before)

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

    def test_unreadable_footnote_keeps_the_original_crop_during_assembly(self):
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
            for bad_footnote in ({"1:1": ""}, {"1:1": "   "}, {"1:1": "\ue050"}, {"1:1": {"status": "rejected", "reason": "empty"}}):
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
                image = "assets/page-1-footnote-1.png"
                self.assertIn(f"]({image})", markdown)
                self.assertGreater((root / image).stat().st_size, 0)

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

    def test_unreferenced_footnote_stays_inline_and_passes_validation(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            assets = root / "assets"
            assets.mkdir()
            pdf = pymupdf.open()
            page = pdf.new_page(width=600, height=800)
            page.insert_text((72, 120), "Body paragraph with no superscript match.", fontsize=10)
            page.insert_text((72, 700), "1 Orphan footnote text.", fontsize=9)
            ocr = [
                {"kind": "text", "bbox": [100, 130, 500, 170], "text": "Body paragraph with no superscript match."},
            ]
            with mock.patch.object(
                assemble_book,
                "footnotes",
                return_value=[{"number": "1", "indices": [1], "text": "Orphan footnote text.", "needs_ocr": False}],
            ):
                text, _, _ = assemble_book.build_page(
                    page,
                    1,
                    ocr,
                    [],
                    0,
                    assets,
                    Counter(),
                    {},
                    {},
                )
            markdown = f"<!-- PDF page 1 -->\n\n{text}\n"
            validation = assemble_book.validate(markdown, root / "book.md", 1, [])
            self.assertEqual(validation["errors"], [])
            self.assertNotIn("[^p1-1]", markdown)
            self.assertIn("Orphan footnote text.", markdown)

    def test_run_ocr2_skips_cached_pages_without_loading_model(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            pdf_path = root / "book.pdf"
            output = root / "ocr"
            output.mkdir()
            doc = pymupdf.open()
            doc.new_page().insert_text((72, 72), "Page one")
            doc.new_page().insert_text((72, 72), "Page two")
            doc.save(pdf_path)
            doc.close()

            for page_number in (1, 2):
                (output / f"page-{page_number}.md").write_text(f"Cached page {page_number}", encoding="utf-8")
                (output / f"page-{page_number}.json").write_text(
                    json.dumps({"page": page_number, "finish_reason": "stop"}),
                    encoding="utf-8",
                )

            with mock.patch.dict(sys.modules, {"tqdm": None, "mlx_vlm": None}):
                reloaded = _load("run_ocr2_no_ocr_deps", "run-ocr2.py")
                processed = reloaded.run_pages(pdf_path, output, model_name="a-model-that-is-not-installed")
            self.assertEqual(processed, 0)

    def test_export_reconciles_footnotes_and_allow_warnings_preserves_book(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "book.md"
            config = root / "book.json"
            strict_out = root / "strict"
            lenient_out = root / "lenient"
            source.write_text(
                "<!-- PDF page 1 -->\n\n"
                "# Chapter 1 Intro\n\n"
                "Body text with orphan note[^p1-2] and unbalanced math $\\frac{1}{2$.\n\n"
                "[^p1-1]: Unused footnote from another section.\n",
                encoding="utf-8",
            )
            config.write_text(
                json.dumps({"title": "Book", "authors": "", "content_start": "Chapter 1 Intro"}),
                encoding="utf-8",
            )
            with self.assertRaises(RuntimeError):
                export_app_book.export_book(source, config, strict_out, allow_warnings=False)

            validation = export_app_book.export_book(source, config, lenient_out, allow_warnings=True)
            self.assertEqual(validation["errors"], [])
            self.assertTrue(validation["warnings"])
            exported_text = (lenient_out / "content.md").read_text(encoding="utf-8")
            self.assertNotIn("[^p1-1]", exported_text)
            self.assertNotIn("[^p1-2]", exported_text)
