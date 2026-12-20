import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("export_app_book", Path(__file__).with_name("export-app-book.py"))
export_app_book = importlib.util.module_from_spec(spec)
spec.loader.exec_module(export_app_book)
math_delimiter_errors = export_app_book.math_delimiter_errors

math_spec = importlib.util.spec_from_file_location("math_issues", Path(__file__).with_name("math_issues.py"))
math_issues_module = importlib.util.module_from_spec(math_spec)
math_spec.loader.exec_module(math_issues_module)
select_formula = math_issues_module.select_formula
formula_jobs = math_issues_module.formula_jobs
repair_math = math_issues_module.repair_math
repair_math_in_text = math_issues_module.repair_math_in_text

ocr_jobs_spec = importlib.util.spec_from_file_location("ocr_jobs", Path(__file__).with_name("ocr_jobs.py"))
ocr_jobs_module = importlib.util.module_from_spec(ocr_jobs_spec)
ocr_jobs_spec.loader.exec_module(ocr_jobs_module)
repetitive = ocr_jobs_module.repetitive

assemble_spec = importlib.util.spec_from_file_location("assemble_book", Path(__file__).with_name("assemble-book.py"))
assemble_book = importlib.util.module_from_spec(assemble_spec)
assemble_spec.loader.exec_module(assemble_book)
validate_book = assemble_book.validate
assemble_latex = assemble_book.latex
repair_ocr_math = assemble_book.repair_ocr_math


class MathDelimiterTests(unittest.TestCase):
    def test_unmapped_glyphs_request_ocr_without_blocking_the_book(self):
        for glyph in ("\ue050", "\ufffd", "\U000f0001", "\U00100010"):
            with self.subTest(glyph=repr(glyph)):
                block = {
                    "spans": [{"text": "3", "size": 7}, {"text": "In", "size": 9, "font": "Roman"}],
                    "text": "3In this equation " + glyph,
                    "bbox": [20, 510, 600, 532],
                    "math_ratio": 0,
                }
                note = assemble_book.footnotes([block], 10)[0]
                self.assertTrue(note["needs_ocr"])
                report = validate_book(note["text"], Path("book.md"), 0, [])
                self.assertEqual(report["errors"], [])
                self.assertIn("unmapped_glyph", report["warnings"])
        self.assertEqual(validate_book("Ω ≤ ∑ α\n◇", Path("book.md"), 0, [])["errors"], [])

    def test_balanced_environment_is_accepted(self):
        text = r"\[\begin{aligned}a &= \left(b\right)\end{aligned}\]"
        self.assertEqual(math_delimiter_errors(text), [])

    def test_escaped_braces_are_not_groups(self):
        text = r"\[\frac{\{1\}}{2}\]"
        self.assertEqual(math_delimiter_errors(text), [])

    def test_unclosed_group_names_its_line(self):
        text = "ok\n" + r"\[\begin{aligned}\frac{1}{2\end{aligned}\]"
        self.assertEqual(math_delimiter_errors(text), ["unbalanced_group:2"])

    def test_left_without_right_is_rejected(self):
        text = r"\[\begin{cases}1 & \left(x\end{cases}\]"
        self.assertEqual(math_delimiter_errors(text), ["unbalanced_left_right:1"])

    def test_one_balanced_region_is_kept(self):
        text = "<|ref|>equation<|/ref|><|det|>[[0, 0, 1, 1]]<|/det|>\n$$a = b$$"
        self.assertEqual(select_formula(text), "$$a = b$$")

    def test_unbalanced_region_is_refused(self):
        self.assertIsNone(select_formula(r"$$\frac{1}{2$$"))

    def test_two_regions_are_refused(self):
        self.assertIsNone(select_formula("$$a$$ $$b$$"))

    def test_formula_job_uses_one_crop_per_equation(self):
        candidates = [{'page': 4, 'issues': [
            {'type': 'unbalanced_group', 'equation': 2, 'image': 'assets/page-4-formula-2.png'},
            {'type': 'unbalanced_left_right', 'equation': 2, 'image': 'assets/page-4-formula-2.png'},
            {'type': 'footnote_needs_ocr', 'number': 1, 'image': 'assets/note.png'},
            {'type': 'unbalanced_group', 'line': 3, 'formula': r'$\frac{1}{2$'},
        ]}]
        self.assertEqual(formula_jobs(candidates), [
            (4, {'type': 'unbalanced_group', 'equation': 2, 'image': 'assets/page-4-formula-2.png'}),
        ])

    def test_outline_mismatch_is_a_warning_not_a_fatal_error(self):
        markdown = "<!-- PDF page 1 -->\n\n# After Effects, or Velvet Revolution\n\nLev Manovich\n"
        outline = [
            [1, "After Effects, or Velvet Revolution", 1],
            [1, "Lev Manovich", 1],
        ]
        result = validate_book(markdown, Path("/tmp/book.md"), 1, outline)
        self.assertEqual(result["errors"], [])
        self.assertEqual(result["warnings"], ["outline_headings"])
        self.assertEqual(result["outline_matches"], 1)
        self.assertEqual(result["outline_entries"], 2)

    def test_page_count_mismatch_remains_a_fatal_error(self):
        markdown = "<!-- PDF page 1 -->\n\n# Title\n"
        result = validate_book(markdown, Path("/tmp/book.md"), 2, [])
        self.assertIn("page_count", result["errors"])

    def test_ocr_joined_math_commands_are_split_during_assembly(self):
        self.assertEqual(repair_ocr_math(r"x \inD"), r"x \in D")
        self.assertEqual(repair_ocr_math(r"A \cupB \capC"), r"A \cup B \cap C")
        self.assertEqual(repair_ocr_math(r"S \subseteqX \notinY"), r"S \subseteq X \notin Y")
        self.assertEqual(repair_ocr_math(r"\forallX \toY \otimesV"), r"\forall X \to Y \otimes V")
        self.assertEqual(repair_ocr_math(r"x \inD_1 + y \cupB^2"), r"x \in D_1 + y \cup B^2")
        self.assertEqual(repair_ocr_math(r"\infty + \index + \mathbb{R} + \toRoman"), r"\infty + \index + \mathbb{R} + \toRoman")

    def test_latex_normalization_repairs_ocr_joins_in_inline_and_display_math(self):
        text = r"Let \(x \inD\) and \[A \cupB = C\] with $S \subseteqT$."
        cleaned = assemble_latex(text)
        self.assertIn(r"$x \in D$", cleaned)
        self.assertIn("$$\nA \\cup B = C\n$$", cleaned)
        self.assertIn(r"$S \subseteq T$", cleaned)

    def test_repair_math_fixes_unbalanced_braces_and_delimiters(self):
        broken_group = r"$$\begin{aligned}\underbrace{x + y\end{aligned}$$"
        repaired_group = repair_math(broken_group)
        self.assertEqual(math_delimiter_errors(repaired_group), [])
        self.assertIn(r"x + y}\end{aligned}", repaired_group)

        broken_right = r"$$\left(a + b\right]\right\}.\right.$$"
        repaired_right = repair_math(broken_right)
        self.assertEqual(math_delimiter_errors(repaired_right), [])

        inline_with_paragraph = "First $a + b$ and\n\n$$\n\\left(c\\right)\n$$\n\nNext $d$."
        self.assertEqual(math_delimiter_errors(repair_math_in_text(inline_with_paragraph)), [])

    def test_repetitive_detects_no_space_latex_hallucination_loops(self):
        loop = r"\widehat{\Delta H}_{jk;\alpha_{3}\alpha_{4}}^{(l)}" * 8
        self.assertTrue(repetitive(loop))
        self.assertFalse(repetitive(r"\sum_{i=1}^n x_i + \sum_{j=1}^m y_j"))

    def test_export_book_handles_adversarial_blank_lines_and_ocr_preamble(self):
        import json
        import tempfile

        recovered = assemble_book.read_ocr("Stray preamble\n<|ref|>text<|/ref|><|det|>[[0, 0, 10, 10]]<|/det|>\nBody")
        self.assertEqual(len(recovered), 1)
        self.assertIn("Body", recovered[0]["text"])

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "book.md"
            source.write_text(
                "<!-- PDF page 1 -->\n\n# Chapter One\n\n\n\n"
                "<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>\n\n\n\n"
                "Paragraph with orphan ref[^p1-9].\n\n$$\nx = 1\n$$\n\n\n\nEnd.\n",
                encoding="utf-8",
            )
            config = root / "config.json"
            config.write_text(
                json.dumps({"title": "Adversarial", "authors": "Author", "content_start": "Chapter One"}),
                encoding="utf-8",
            )
            exported = root / "out"
            validation = export_app_book.export_book(source, config, exported, allow_warnings=True)
            self.assertEqual(validation["errors"], [])
            self.assertNotIn("\n\n\n", (exported / "content.md").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
