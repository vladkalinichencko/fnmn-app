"""Re-OCR formula crops whose braces or delimiters do not determine one repair."""

import json

import ocr_jobs
from math_issues import formula_jobs, select_formula


def record_formula(overrides: dict, page: int, equation: object, text: str) -> str | None:
    key = f"{page}:{equation}"
    formula = select_formula(text)
    if formula:
        overrides[key] = formula
    else:
        overrides[key] = {"status": "rejected", "reason": "unbalanced"}
    return formula


def main() -> None:
    options = ocr_jobs.parse(__doc__)
    candidates = json.loads(options.candidates.read_text())
    jobs = formula_jobs(candidates)
    raw = options.output.parent / "formula-ocr"
    raw.mkdir(parents=True, exist_ok=True)
    overrides = json.loads(options.output.read_text()) if options.output.exists() else {}

    def select(page, issue, text):
        return record_formula(overrides, page, issue["equation"], text)

    def metrics(issue, result, seconds, value):
        return {
            "equation": issue["equation"],
            "accepted": value is not None,
            "generation_tokens": result.generation_tokens,
            "finish_reason": result.finish_reason,
            "wall_seconds": seconds,
        }

    if options.rebuild_only:
        for page, issue in jobs:
            raw_path = raw / f"{page}-{issue['equation']}.md"
            if raw_path.exists():
                select(page, issue, raw_path.read_text())
        ocr_jobs.save(options.output, overrides)
        return

    ocr_jobs.run(
        jobs,
        candidates=options.candidates,
        output=options.output,
        raw=raw,
        overrides=overrides,
        model_name=options.model,
        label="Formula OCR",
        unit="formula",
        key=lambda issue: issue["equation"],
        select=select,
        metrics=metrics,
    )


if __name__ == "__main__":
    main()
