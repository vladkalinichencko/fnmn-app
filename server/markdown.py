"""The Markdown every package carries: math in `$`/`$$`, and a blank line only where a paragraph ends.

The app draws each blank-line block as one paragraph, so a display formula that sits inside a
sentence must stay attached to the text around it by single newlines.
"""

from __future__ import annotations

import html
import re
from html.parser import HTMLParser

SENTENCE_END = re.compile(r"[.!?»\")\]]\s*$")
CONTINUATION = re.compile(r"^(?:[a-zа-яё,;.)]|(?:where|which|with|and|or|so|then|for|in|is|are|since|because|that)\b)")


SITE_HEADER = re.compile(r"\A\s*#{1,6} \[[^\]]+\]\([^)]*\)[ \t]*\n+")
BYLINE = re.compile(r"\A((?:\s*#{1,6} .+\n+|\s*!\[[^\]]*\]\([^)]*\)\n+)*)\s*[*_]?By [^\n]{1,60}?[*_]?\n\n", re.IGNORECASE)


HEADING = re.compile(r"^(#{1,6}) (.+)$", re.MULTILINE)
LONG_HEADING = 200
CODE = re.compile(r"(```.*?```)", re.DOTALL)
INLINE_CODE_OR_MATH = re.compile(r"(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)|\$\$.*?\$\$|(?<!\\)\$[^$\n]+?\$", re.DOTALL)
BOLD = re.compile(r"(?<!\*)\*\*(?!\*)")
STARS = re.compile(r"\*{3,}")
JOINED_BOLD = re.compile(r"([^\s*])\*{4}(?=[^\s*])")
OPENING_PUNCTUATION = "«„“‘([{—–-"
CLOSING_PUNCTUATION = "»”’)]}.,:;!?…"


RULE = re.compile(r"[ \t]*([-*_])(?:[ \t]*\1){2,}[ \t]*")
HTML_TABLE = re.compile(r"<table\b[^>]*>.*?</table>", re.IGNORECASE | re.DOTALL)
PERMALINK_LINK = re.compile(r"\[[\s#¶§🔗⚓\u200b\u2060\ufeff]*\]\([^)]*\)")
FRAGMENT_LINK = re.compile(r"\[([^\]]+)\]\(([^)\s]*#[^)\s]+)\)")
LEGACY_FENCE = re.compile(r"^```fnmn-(interactive|video)[ \t]*$", re.MULTILINE)
GLUED_OPEN_LINK = re.compile(r"([A-Za-zА-Яа-яёЁ])(\[(?![\d^]+\])[^\]\n]+\]\(https?://[^)\n]+\))")
GLUED_CLOSE_LINK = re.compile(r"(\[[^\]\n]+\]\(https?://[^)\n]+\))([A-Za-zА-Яа-яёЁ])")
ADJACENT_LINKS = re.compile(r"(\]\([^)\n]+\))(\[(?![\[\d^]+\])[^\]\n]+\]\([^)\n]+\))")
GLUED_REED_FENCE = re.compile(r"([^\n])(```reed-(?:interactive|video)\b)")
INLINE_BR = re.compile(r"<br\s*/?>", re.IGNORECASE)
INLINE_SUP = re.compile(r"<sup\b[^>]*>([^<]+)</sup>", re.IGNORECASE)
INLINE_SUB = re.compile(r"<sub\b[^>]*>([^<]+)</sub>", re.IGNORECASE)
INLINE_STRONG = re.compile(r"<(?:strong|b)\b[^>]*>([^<]+)</(?:strong|b)>", re.IGNORECASE)
INLINE_EM = re.compile(r"<(?:em|i)\b[^>]*>([^<]+)</(?:em|i)>", re.IGNORECASE)
SAFE_ENTITIES = re.compile(
    r"&(?:#0*39|#x0*27|apos|quot|amp|nbsp|mdash|ndash|hellip|lsquo|rsquo|ldquo|rdquo);",
    re.IGNORECASE,
)
_SUPERSCRIPTS = str.maketrans("0123456789+-=()", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾")
_SUBSCRIPTS = str.maketrans("0123456789+-=()", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎")


def normalize(markdown: str) -> str:
    upgraded = GLUED_REED_FENCE.sub(r"\1\n\n\2", upgrade_fences(without_page_chrome(markdown)))
    return join_display_math(
        tex_delimiters(
            _outside_code(
                upgraded,
                lambda text: bold_runs(
                    spaced_links(
                        headings(
                            without_rules(
                                inline_html(html_tables(text))
                            )
                        )
                    )
                ),
            )
        )
    )


def upgrade_fences(markdown: str) -> str:
    return LEGACY_FENCE.sub(r"```reed-\1", markdown)


class _TableParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.rows: list[list[str]] = []
        self._row: list[str] | None = None
        self._cell: list[str] | None = None
        self._colspan = 1
        self._sup = False
        self._sub = False

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        name = tag.lower()
        if name == "tr":
            self._row = []
        elif name in {"td", "th"}:
            self._cell = []
            span = dict(attrs).get("colspan") or "1"
            self._colspan = int(span) if span.isdigit() and int(span) > 0 else 1
        elif self._cell is not None:
            if name == "br":
                self._cell.append(" ")
            elif name == "sup":
                self._sup = True
            elif name == "sub":
                self._sub = True
            elif name in {"strong", "b"}:
                self._cell.append("**")
            elif name in {"em", "i"}:
                self._cell.append("*")

    def handle_endtag(self, tag: str) -> None:
        name = tag.lower()
        if name == "tr" and self._row is not None:
            if self._row:
                self.rows.append(self._row)
            self._row = None
        elif name in {"td", "th"} and self._cell is not None and self._row is not None:
            value = " ".join("".join(self._cell).split()).replace("|", "\\|")
            self._row.append(value)
            for _ in range(self._colspan - 1):
                self._row.append("")
            self._cell = None
            self._colspan = 1
        elif self._cell is not None:
            if name == "sup":
                self._sup = False
            elif name == "sub":
                self._sub = False
            elif name in {"strong", "b"}:
                self._cell.append("**")
            elif name in {"em", "i"}:
                self._cell.append("*")

    def handle_data(self, data: str) -> None:
        if self._cell is None:
            return
        if self._sup:
            self._cell.append(_format_sup(data))
        elif self._sub:
            self._cell.append(_format_sub(data))
        else:
            self._cell.append(data)


def _format_sup(text: str) -> str:
    stripped = text.strip()
    if stripped and all(ch in "0123456789+-=()" for ch in stripped):
        return stripped.translate(_SUPERSCRIPTS)
    return f"^{stripped}" if stripped else ""


def _format_sub(text: str) -> str:
    stripped = text.strip()
    if stripped and all(ch in "0123456789+-=()" for ch in stripped):
        return stripped.translate(_SUBSCRIPTS)
    return f"_{stripped}" if stripped else ""


def pipe_table(rows: list[list[str]]) -> str:
    if not rows:
        return ""
    width = max(len(row) for row in rows)
    padded = [row + [""] * (width - len(row)) for row in rows]
    lines = ["| " + " | ".join(row) + " |" for row in padded]
    lines.insert(1, "| " + " | ".join("---" for _ in range(width)) + " |")
    return "\n".join(lines)


def html_tables(markdown: str) -> str:
    """Turns raw HTML tables (such as OCR output from DeepSeek-OCR-2) into GFM pipe tables."""

    def convert(match: re.Match) -> str:
        parser = _TableParser()
        parser.feed(match.group(0))
        parser.close()
        return "\n\n" + pipe_table(parser.rows) + "\n\n" if parser.rows else ""

    converted = HTML_TABLE.sub(convert, markdown)
    return re.sub(r"\n{3,}", "\n\n", converted).strip("\n") if converted != markdown else markdown


def inline_html(markdown: str) -> str:
    """Rewrites stray inline HTML tags and typographic entities outside inline code and math."""
    result: list[str] = []
    pos = 0
    for match in INLINE_CODE_OR_MATH.finditer(markdown):
        result.append(_clean_inline_html_chunk(markdown[pos : match.start()]))
        result.append(match.group(0))
        pos = match.end()
    result.append(_clean_inline_html_chunk(markdown[pos:]))
    return "".join(result)


def _clean_inline_html_chunk(text: str) -> str:
    text = INLINE_BR.sub("\n", text)
    text = INLINE_SUP.sub(lambda m: _format_sup(m.group(1)), text)
    text = INLINE_SUB.sub(lambda m: _format_sub(m.group(1)), text)
    text = INLINE_STRONG.sub(lambda m: f"**{m.group(1).strip()}**" if m.group(1).strip() else "", text)
    text = INLINE_EM.sub(lambda m: f"*{m.group(1).strip()}*" if m.group(1).strip() else "", text)
    text = SAFE_ENTITIES.sub(lambda m: " " if m.group(0).lower() == "&nbsp;" else html.unescape(m.group(0)), text)
    return text


def spaced_links(markdown: str) -> str:
    """Restores a missing space when a word is glued straight to an inline link outside code and math."""
    result: list[str] = []
    pos = 0
    for match in INLINE_CODE_OR_MATH.finditer(markdown):
        result.append(_space_links_chunk(markdown[pos : match.start()]))
        result.append(match.group(0))
        pos = match.end()
    result.append(_space_links_chunk(markdown[pos:]))
    return "".join(result)


def _space_links_chunk(text: str) -> str:
    text = ADJACENT_LINKS.sub(r"\1 \2", text)
    text = GLUED_OPEN_LINK.sub(r"\1 \2", text)
    return GLUED_CLOSE_LINK.sub(r"\1 \2", text)


def without_rules(markdown: str) -> str:
    """A horizontal rule would be a paragraph of its own, a plate with a line on it, so it goes. A `---` right under
    a line of text is that line's heading mark and stays."""

    lines = markdown.split("\n")
    kept = [line for index, line in enumerate(lines) if not (RULE.fullmatch(line) and (index == 0 or not lines[index - 1].strip()))]
    return re.sub(r"\n{3,}", "\n\n", "\n".join(kept))


def _outside_code(markdown: str, change) -> str:
    pieces = CODE.split(markdown)
    return "".join(piece if index % 2 else change(piece) for index, piece in enumerate(pieces))


def headings(markdown: str) -> str:
    """A heading is bold already, so bold marks inside it go; permalink anchors (`#`, `¶`, `§`, invisible
    word-joiners) and same-page fragment links unwrap cleanly; duplicated anchor text collapses; empty
    headings drop; and a heading as long as a paragraph becomes a paragraph."""

    def plain(match: re.Match) -> str:
        text = match.group(2).replace("\xa0", " ").replace("**", "")
        text = PERMALINK_LINK.sub("", text)
        text = re.sub(r"\]\([^)\s]*#[^)\s]+\)\[", lambda _: "](__sep__)[", text)
        text = text.replace("](__sep__)[", "](https://local/#s) [")
        first_fragment = FRAGMENT_LINK.match(text.strip())
        if first_fragment:
            label = first_fragment.group(1).strip()
            rest = text.strip()[first_fragment.end() :].strip()
            if label and rest:
                plain_rest = re.sub(r"\$[^$]+\$", "", rest)
                if rest.casefold() == label.casefold() or re.sub(r"\s+", " ", plain_rest).strip().casefold() == re.sub(r"\s+", " ", label).strip().casefold():
                    text = rest
        text = FRAGMENT_LINK.sub(r"\1", text)
        text = re.sub(r"\s{2,}", " ", text).strip()
        if not text:
            return ""
        return text if len(plain_title(text)) > LONG_HEADING else f"{match.group(1)} {text}"

    cleaned = re.sub(r"^(#{1,6})[ \t]*(.*)$", plain, markdown, flags=re.MULTILINE)
    return re.sub(r"\n{3,}", "\n\n", cleaned).strip("\n") if cleaned != markdown else markdown


def bold_runs(markdown: str) -> str:
    """Repairs `**` the way HTML leaves it: `**a****b**` from two `<b>` in a row becomes one run, and a run gets
    its space back where Markdown would not read its marks, as in `**Eyes:**green`, or where it follows a link."""
    return "\n\n".join(_spaced_bold(paragraph) for paragraph in re.split(r"\n[ \t]*\n", markdown))


def _spaced_bold(paragraph: str) -> str:
    """A paragraph with any other run of three or more stars is left as it came: `****X****` may be a `<b>` inside
    a `<b>` or two empty ones, and its marks cannot be paired."""
    if any(not _joins_bold(paragraph, run) for run in STARS.finditer(paragraph)):
        return paragraph
    paragraph = JOINED_BOLD.sub(
        lambda m: m.group(1) + ("" if m.group(1) in "«„“‘([{" or paragraph[m.end()] in CLOSING_PUNCTUATION else " "),
        paragraph,
    )
    marks = _bold_marks(paragraph)
    if len(marks) % 2:
        return paragraph
    empty = [(marks[k], marks[k + 1]) for k in range(0, len(marks), 2) if not paragraph[marks[k] + 2 : marks[k + 1]].strip()]
    for start, end in reversed(empty):
        paragraph = paragraph[:start] + paragraph[start + 2 : end] + paragraph[end + 2 :]
    marks = _bold_marks(paragraph)
    for k in reversed(range(len(marks))):
        i = marks[k]
        before = paragraph[i - 1] if i > 0 else " "
        after = paragraph[i + 2] if i + 2 < len(paragraph) else " "
        if k % 2 == 0:
            if (before.isalnum() and punctuation(after) and after not in CLOSING_PUNCTUATION) or (
                before in ")]" and (after.isalnum() or after in "«—–")
            ):
                paragraph = paragraph[:i] + " " + paragraph[i:]
        elif punctuation(before) and before not in OPENING_PUNCTUATION and after.isalnum():
            paragraph = paragraph[: i + 2] + " " + paragraph[i + 2 :]
    return paragraph


def _joins_bold(paragraph: str, run: re.Match) -> bool:
    """`****` between two characters inside a bold run: one `<b>` closing right where the next opens."""
    start, end = run.span()
    if end - start != 4 or start == 0 or end == len(paragraph) or paragraph[start - 1].isspace() or paragraph[end].isspace():
        return False
    marks = len([i for i in _bold_marks(paragraph) if i < start]) + 2 * len([r for r in STARS.finditer(paragraph, 0, start)])
    return marks % 2 == 1


def punctuation(character: str) -> bool:
    return not character.isalnum() and not character.isspace()


def _bold_marks(paragraph: str) -> list[int]:
    """Every `**` outside code and math that can open or close a run: one with spaces on both sides is text."""
    spans = [match.span() for match in INLINE_CODE_OR_MATH.finditer(paragraph)]
    return [
        match.start()
        for match in BOLD.finditer(paragraph)
        if not any(a <= match.start() < b for a, b in spans)
        and not ((paragraph[match.start() - 1] if match.start() else " ").isspace() and (paragraph[match.end()] if match.end() < len(paragraph) else " ").isspace())
    ]



def without_page_chrome(markdown: str) -> str:
    """Drops what the page wraps around the article: a first heading that only links to the site's home,
    and a short "By …" line before the text. Neither is part of what the reader came for."""
    markdown = SITE_HEADER.sub("", markdown, count=1)
    return BYLINE.sub(r"\1", markdown, count=1)


def had_site_header(markdown: str) -> bool:
    return SITE_HEADER.match(markdown) is not None


def plain_title(heading: str) -> str:
    """A heading as a title: links keep their text, emphasis and code marks go."""
    text = re.sub(r"!\[([^\]]*)\]\([^)]*\)", r"\1", heading)
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text)
    return re.sub(r"[*_`]", "", text).strip()


def page_title(title: str) -> str:
    """A browser tab title without the site name it ends with: "Article – vfxblog" becomes "Article"."""
    return re.sub(r"\s+[–—|·-]\s+[^–—|·]{1,30}$", "", title).strip() or title


def first_heading(markdown: str) -> str | None:
    return next((plain_title(line[2:]) for line in markdown.splitlines() if line.startswith("# ")), None)


def material_title(title: str | None, body: str, fallback: str) -> str:
    """The name every screen shows: the page's own title without the site it ends with, else the first heading
    of the text, else the address it came from."""
    if title and title.strip():
        return page_title(title)
    return first_heading(body) or fallback


def tex_delimiters(markdown: str) -> str:
    """Turns `\\[ … \\]` into `$$ … $$` and `\\( … \\)` into `$ … $`, leaving code and existing `$` math untouched.
    A line break `\\\\[4pt]` inside LaTeX is not an opening bracket. A `$…$` written inside the brackets, as in
    `\\text{for $x$}`, would end the formula early, so its dollars go and the text stays."""
    pieces = re.split(r"(```.*?```|`[^`\n]*`|\$\$.*?\$\$)", markdown, flags=re.DOTALL)
    for index in range(0, len(pieces), 2):
        piece = re.sub(r"(?<!\\)\\\[(.+?)(?<!\\)\\\]", lambda m: f"$${_without_dollars(m.group(1))}$$", pieces[index], flags=re.DOTALL)
        pieces[index] = re.sub(r"(?<!\\)\\\((.+?)(?<!\\)\\\)", lambda m: f"${_without_dollars(m.group(1)).strip()}$", piece, flags=re.DOTALL)
    return "".join(pieces)


def _without_dollars(formula: str) -> str:
    return re.sub(r"(?<!\\)\$", "", formula)


def join_display_math(markdown: str) -> str:
    """Glues a `$$` block to the paragraph before and after it when the sentence runs through it."""
    blocks = re.split(r"\n[ \t]*\n", markdown)
    merged: list[str] = []
    glue_next = False
    for block in blocks:
        stripped = block.strip()
        is_math = stripped.startswith("$$") and stripped.endswith("$$") and len(stripped) > 4
        if is_math and merged and _runs_on(merged[-1]):
            merged[-1] = merged[-1].rstrip() + "\n" + stripped
            glue_next = True
            continue
        if glue_next and stripped and CONTINUATION.match(stripped):
            merged[-1] = merged[-1] + "\n" + stripped
        else:
            merged.append(block)
        glue_next = False
    return "\n\n".join(merged)


def _runs_on(paragraph: str) -> bool:
    last = paragraph.rstrip()
    if not last or last.lstrip().startswith(("#", "```", "|", ">", "!")):
        return False
    return not SENTENCE_END.search(last)
