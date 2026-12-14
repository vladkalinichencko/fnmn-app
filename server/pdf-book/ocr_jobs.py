"""The one re-OCR pass: load the model once, run every job, keep the raw answer and its metrics."""

from __future__ import annotations

import argparse
import json
import re
import time
from collections.abc import Callable
from pathlib import Path

PROMPT = "<|grounding|>Convert the document to markdown."
MODEL = "mlx-community/DeepSeek-OCR-2-bf16"
_CHAR_LOOP = re.compile(r"(.{8,80}?)\1{4,}", re.S)


def ngram_blocker(size: int):
    def block(tokens, logits):
        history = tokens.tolist()
        if len(history) >= size:
            prefix = history[-(size - 1):]
            banned = {
                history[index + size - 1]
                for index in range(len(history) - size + 1)
                if history[index:index + size - 1] == prefix
            }
            if banned:
                logits[..., list(banned)] = -float("inf")
        return logits
    return block


def repetitive(text: str) -> bool:
    if _CHAR_LOOP.search(text):
        return True
    tokens = text.split()
    for size in range(1, min(12, len(tokens) // 8) + 1):
        for start in range(len(tokens) - size * 8 + 1):
            phrase = tokens[start:start + size]
            if all(
                tokens[start + repeat * size:start + (repeat + 1) * size] == phrase
                for repeat in range(1, 8)
            ):
                return True
    return False


def parse(description: str) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("candidates", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--model", default=MODEL)
    parser.add_argument("--rebuild-only", action="store_true")
    return parser.parse_args()


def save(output: Path, overrides: dict) -> None:
    incoming = output.with_suffix(".json.incoming")
    incoming.write_text(json.dumps(overrides, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    incoming.replace(output)


def run(
    jobs: list[tuple[int, dict]],
    *,
    candidates: Path,
    output: Path,
    raw: Path,
    overrides: dict,
    model_name: str,
    label: str,
    unit: str,
    key: Callable[[dict], object],
    select: Callable[[int, dict, str], object],
    metrics: Callable[[dict, object, float, object], dict],
) -> None:
    """`key` names a job in `overrides`; `select` writes the chosen answer there and returns it; `metrics`
    describes one call."""
    pending = [(page, issue) for page, issue in jobs if f"{page}:{key(issue)}" not in overrides]
    if not pending:
        save(output, overrides)
        return
    from mlx_vlm import generate, load
    from mlx_vlm.prompt_utils import apply_chat_template
    from tqdm import tqdm

    model, processor = load(model_name, trust_remote_code=False)
    prompt = apply_chat_template(processor, model.config, PROMPT, num_images=1)
    for page, issue in tqdm(pending, desc=label, unit=unit):
        name = key(issue)
        started = time.monotonic()
        image = candidates.parent / issue["image"]
        result = generate(model, processor, prompt=prompt, image=str(image), max_tokens=3072, temperature=0.0)
        if result.finish_reason == "length" or repetitive(result.text):
            result = generate(
                model,
                processor,
                prompt=prompt,
                image=str(image),
                max_tokens=3072,
                temperature=0.0,
                logits_processors=[ngram_blocker(20)],
            )
        value = select(page, issue, result.text)
        (raw / f"{page}-{name}.md").write_text(result.text)
        (raw / f"{page}-{name}.json").write_text(json.dumps({
            "page": page, **metrics(issue, result, time.monotonic() - started, value),
        }, indent=2) + "\n")
        save(output, overrides)
