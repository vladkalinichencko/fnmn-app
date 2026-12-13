"""OCR page images or a complete PDF with DeepSeek-OCR-2 on MLX."""

import argparse
import json
import time
from pathlib import Path
from tempfile import TemporaryDirectory

import pymupdf


def page_cached(directory: Path, page: int) -> bool:
    md_path = directory / f'page-{page}.md'
    meta_path = directory / f'page-{page}.json'
    if not (md_path.exists() and meta_path.exists()):
        return False
    try:
        json.loads(meta_path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return False
    return True


def ngram_blocker(size):
    def block(tokens, logits):
        history = tokens.tolist()
        if len(history) >= size:
            prefix = history[-(size - 1):]
            banned = {history[i + size - 1] for i in range(len(history) - size + 1)
                      if history[i:i + size - 1] == prefix}
            if banned:
                logits[..., list(banned)] = -float('inf')
        return logits
    return block


def repetitive(text):
    tokens = text.split()
    for size in range(1, min(12, len(tokens) // 8) + 1):
        for start in range(len(tokens) - size * 8 + 1):
            phrase = tokens[start:start + size]
            if all(tokens[start + repeat * size:start + (repeat + 1) * size] == phrase
                   for repeat in range(1, 8)):
                return True
    return False


def metrics(result, page, seconds, ngram):
    values = {key: getattr(result, key) for key in [
        'prompt_tokens', 'generation_tokens', 'generation_tps', 'peak_memory', 'finish_reason',
    ]}
    values.update(page=page, wall_seconds=seconds, no_repeat_ngram=ngram)
    return values


def _write_json(path: Path, payload: dict) -> None:
    incoming = path.with_suffix('.json.incoming')
    incoming.write_text(json.dumps(payload, indent=2) + '\n', encoding='utf-8')
    incoming.replace(path)


def run_pages(
    pdf_path: Path,
    output: Path,
    *,
    model_name: str = 'mlx-community/DeepSeek-OCR-2-bf16',
    pages: list[int] | None = None,
    no_repeat_ngram: int = 0,
    retry_ngram: int = 20,
) -> int:
    output.mkdir(parents=True, exist_ok=True)
    document = pymupdf.open(pdf_path)
    try:
        requested = list(pages) if pages is not None else list(range(1, len(document) + 1))
        invalid_pages = [page for page in requested if page < 1 or page > len(document)]
        if invalid_pages:
            raise ValueError(f'pages outside the PDF: {invalid_pages}')
        pending = [page for page in requested if not page_cached(output, page)]
        if not pending:
            return 0

        from mlx_vlm import generate, load
        from mlx_vlm.prompt_utils import apply_chat_template
        from tqdm import tqdm

        started = time.monotonic()
        model, processor = load(model_name, trust_remote_code=False)
        print(f'Model loaded in {time.monotonic() - started:.2f}s', flush=True)
        prompt = apply_chat_template(
            processor, model.config,
            '<|grounding|>Convert the document to markdown.', num_images=1,
        )

        def run(image, ngram):
            return generate(
                model, processor, prompt=prompt, image=str(image),
                max_tokens=6144, temperature=0.0,
                logits_processors=[ngram_blocker(ngram)] if ngram else None,
            )

        with TemporaryDirectory() as temp_dir:
            progress = tqdm(pending, desc='DeepSeek-OCR-2', unit='page')
            for page in progress:
                page_started = time.monotonic()
                image = Path(temp_dir) / 'page.png'
                document[page - 1].get_pixmap(dpi=140).save(image)
                result = run(image, no_repeat_ngram)
                first_seconds = time.monotonic() - page_started
                retried = not no_repeat_ngram and (result.finish_reason == 'length' or repetitive(result.text))
                if retried:
                    (output / f'page-{page}.first.md').write_text(result.text, encoding='utf-8')
                    _write_json(output / f'page-{page}.first.json', metrics(result, page, first_seconds, 0))
                    result = run(image, retry_ngram)
                (output / f'page-{page}.md').write_text(result.text, encoding='utf-8')
                page_metrics = metrics(result, page, time.monotonic() - page_started,
                                       retry_ngram if retried else no_repeat_ngram)
                page_metrics['retried'] = retried
                _write_json(output / f'page-{page}.json', page_metrics)
                progress.set_postfix(tokens=result.generation_tokens, seconds=f'{page_metrics["wall_seconds"]:.1f}',
                                     finish=result.finish_reason, retried=retried)
        return len(pending)
    finally:
        document.close()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('pdf', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--model', default='mlx-community/DeepSeek-OCR-2-bf16')
    parser.add_argument('--pages', nargs='+', type=int)
    parser.add_argument('--no-repeat-ngram', type=int, default=0)
    parser.add_argument('--retry-ngram', type=int, default=20)
    options = parser.parse_args()
    try:
        run_pages(
            options.pdf,
            options.output,
            model_name=options.model,
            pages=options.pages,
            no_repeat_ngram=options.no_repeat_ngram,
            retry_ngram=options.retry_ngram,
        )
    except ValueError as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
