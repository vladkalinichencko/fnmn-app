"""The grounding blocks DeepSeek-OCR wraps each region in: its kind, its box, and the text that follows."""

from __future__ import annotations

import json
import re

MARKER = re.compile(r"<\|ref\|>.*?<\|/ref\|><\|det\|>.*?<\|/det\|>\s*", re.S)
BLOCK = re.compile(r"<\|ref\|>(.*?)<\|/ref\|><\|det\|>(.*?)<\|/det\|>\s*", re.S)


def strip(text: str) -> str:
    """The text of every grounded region, in order, without its markers."""
    matches = list(MARKER.finditer(text))
    if not matches:
        return text.strip()
    return "\n\n".join(
        text[match.end():matches[i + 1].start() if i + 1 < len(matches) else len(text)].strip()
        for i, match in enumerate(matches)
    ).strip()


def _parse_bbox(raw: str) -> list[int]:
    try:
        parsed = json.loads(raw)
        if isinstance(parsed, list) and parsed and isinstance(parsed[0], list) and len(parsed[0]) >= 4:
            return [int(v) for v in parsed[0][:4]]
    except (ValueError, TypeError):
        pass
    numbers = re.findall(r"-?\d+(?:\.\d+)?", raw)
    if len(numbers) >= 4:
        return [int(float(v)) for v in numbers[:4]]
    return [0, 0, 0, 0]


def blocks(text: str) -> list[dict]:
    """Every grounded region: its kind, its box, and the text that follows it."""
    matches = list(BLOCK.finditer(text))
    if (text[: matches[0].start()] if matches else text).strip():
        raise ValueError("OCR text outside grounding blocks")
    return [
        {
            "kind": match[1],
            "bbox": _parse_bbox(match[2]),
            "text": text[match.end(): matches[i + 1].start() if i + 1 < len(matches) else len(text)].strip(),
        }
        for i, match in enumerate(matches)
    ]
