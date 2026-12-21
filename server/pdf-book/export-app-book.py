"""Turn a verified book Markdown file into a self-contained application bundle."""

import argparse
import json
from pathlib import Path
import re
import shutil
from runpy import run_path

from math_issues import math_issues

normalize = run_path(str(Path(__file__).resolve().parents[1] / 'markdown.py'))['normalize']

HEADING = re.compile(r'^(#+) (.+)$', re.M)
NUMBER = re.compile(r'^(?:\d+(?:\.\d+)*|∞(?:\.\d+)*|[A-Z]\.\d+(?:\.\d+)*)\s+')
PAGE = re.compile(r'^<!-- PDF page \d+ -->\s*$', re.M)
FOOTNOTE_DEFINITION = re.compile(r'^\[\^[^]]+\]:', re.M)
def math_delimiter_errors(text):
    return [f'{issue["type"]}:{issue["line"]}' for issue in math_issues(text)]


def section_bounds(text, title):
    headings = list(HEADING.finditer(text))
    for index, match in enumerate(headings):
        if match[2].strip() == title:
            level = len(match[1])
            end = next((other.start() for other in headings[index + 1:]
                        if len(other[1]) <= level), len(text))
            return match.start(), end
    raise ValueError(f'heading not found: {title}')


def clean_heading(level, title):
    title = re.sub(r'^\$\\infty(?:\.\d+)*\$\s*(?:\.\d+)*\s*', '', title)
    title = NUMBER.sub('', title).strip()
    return re.sub(r'^[A-Z]\s+', '', title) if level == 1 else title


def join_pages(left, right):
    left, right = left.rstrip(), right.lstrip()
    if not left:
        return right
    if not right:
        return left
    first_line, last_line = right.partition('\n')[0], left.rpartition('\n')[2]
    if re.fullmatch(r'(?:\d+(?:\.\d+)*|[A-Z]|[IVXLCDM]+)\s+.+\s+\d+', last_line):
        return left + '\n\n' + right
    if re.search(r'\d+\n[A-Z][^\n]* \d+$', left[-512:]):
        return left + '\n\n' + right
    block_boundary = (first_line.startswith(('#', '$$', '```', '![', '-', '* '))
                      or last_line.startswith(('#', '$$', '```', '![', '-', '* '))
                      or last_line.endswith(('$$', '```')))
    continues = left[-1] not in '.!?;:' or right[0].islower()
    return left + (' ' if continues and not block_boundary else '\n\n') + right


def reconcile_footnotes(body, footnote_blocks):
    referenced = set(re.findall(r'\[\^([^]]+)\](?!:)', body))
    kept = []
    defined = set()
    for block in footnote_blocks:
        for entry in re.split(r'(?m)^(?=\[\^[^]]+\]:)', block.strip()):
            entry = entry.strip()
            match = re.match(r'^\[\^([^]]+)\]:', entry)
            if not match:
                continue
            label = match[1]
            if label in referenced and label not in defined:
                kept.append(entry)
                defined.add(label)
    if referenced - defined:
        body = re.sub(
            r'\[\^([^]]+)\](?!:)',
            lambda match: match[0] if match[1] in defined else '',
            body,
        )
    return body, kept


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path)
parser.add_argument('config', type=Path)
parser.add_argument('output', type=Path)
parser.add_argument('--allow-warnings', action='store_true')


def export_book(source: Path, config_path: Path, output: Path, *, allow_warnings: bool = False):
    config = json.loads(config_path.read_text())
    text = source.read_text()
    start, _ = section_bounds(text, config['content_start'])
    text = text[start:]
    for title in config.get('drop_sections', []):
        try:
            begin, end = section_bounds(text, title)
        except ValueError:
            continue
        text = text[:begin] + text[end:]

    pages, footnotes = [], []
    for page in PAGE.split(text):
        definition = FOOTNOTE_DEFINITION.search(page)
        if definition:
            footnotes.append(page[definition.start():].strip())
            page = page[:definition.start()]
        pages.append(page.strip())
    text = ''
    for page in pages:
        text = join_pages(text, page)
    text, footnotes = reconcile_footnotes(text, footnotes)
    if footnotes:
        text += '\n\n' + '\n\n'.join(footnotes)
    if config.get('strip_heading_numbers', True):
        text = HEADING.sub(lambda match: f'{match[1]} {clean_heading(len(match[1]), match[2])}', text)
    text = re.sub(r'!\[Figure from PDF page \d+\]', '![Figure]', text)
    text = re.sub(r'\n{3,}', '\n\n', normalize(text)).strip() + '\n'

    output.mkdir(parents=True, exist_ok=True)
    (output / 'content.md').write_text(text)
    assets = output / 'assets'
    assets.mkdir(exist_ok=True)
    images = re.findall(r'!\[[^]]*\]\(([^)]+)\)', text)
    for image in images:
        asset_source = source.parent / image
        shutil.copy2(asset_source, assets / Path(image).name)

    toc = [{'ordinal': index, 'level': len(match[1]), 'title': match[2].strip()}
           for index, match in enumerate(HEADING.finditer(text), 1)]
    metadata = {key: value for key, value in config.items()
                if key not in {'content_start', 'drop_sections', 'strip_heading_numbers'}}
    metadata.update(schema_version=1, content_file='content.md', assets_directory='assets', toc=toc)
    (output / 'metadata.json').write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + '\n')

    errors = []
    quality_issues = []
    if '<!-- PDF page ' in text or 'Figure from PDF page ' in text:
        errors.append('page_markers')
    if any(match[2].strip() in config.get('drop_sections', []) for match in HEADING.finditer(text)):
        errors.append('dropped_sections')
    if any(NUMBER.match(match[2]) or re.match(r'^\$\\infty', match[2])
           or (len(match[1]) == 1 and re.match(r'^[A-Z]\s+', match[2]))
           for match in HEADING.finditer(text)):
        quality_issues.append('numbered_headings')
    if any(not (output / image).exists() for image in images):
        errors.append('missing_images')
    references = set(re.findall(r'\[\^([^]]+)\](?!:)', text))
    definitions = set(re.findall(r'^\[\^([^]]+)\]:', text, re.M))
    if references != definitions:
        errors.append('footnote_links')
    if '\n\n\n' in text:
        errors.append('excess_blank_lines')
    outside_code = re.sub(r'```.*?```', '', text, flags=re.S)
    if re.search(r'<table\b', outside_code, re.I):
        quality_issues.append('raw_html_tables')
    quality_issues.extend(math_delimiter_errors(text))
    warnings = quality_issues if allow_warnings else []
    if not allow_warnings:
        errors.extend(quality_issues)
    validation = {'headings': len(toc), 'images': len(images), 'errors': errors, 'warnings': warnings}
    (output / 'validation.json').write_text(json.dumps(validation, indent=2) + '\n')
    if errors:
        raise RuntimeError(f'app export validation failed: {errors}')
    return validation


def main():
    options = parser.parse_args()
    export_book(options.source, options.config, options.output, allow_warnings=options.allow_warnings)


if __name__ == '__main__':
    main()
