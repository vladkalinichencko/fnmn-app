"""Math defects a mechanical cleaner must not repair."""

import re

from grounding import strip as strip_grounding


MATH_REGION = re.compile(
    r'\$\$.*?\$\$|\\\[.*?\\\]|\\\(.*?\\\)|(?<!\$)\$(?!\$)[^$\n]+?(?<!\$)\$(?!\$)'
    r'|\\begin\{(aligned|cases|gather|equation\*?)\}.*?\\end\{\1\}',
    re.S)
FORMULA_TYPES = {'unbalanced_group', 'unbalanced_left_right'}
_LEFT_TOKEN = re.compile(r'\\left(?![a-zA-Z])(\s*\.)?')
_RIGHT_TOKEN = re.compile(r'\\right(?![a-zA-Z])(\s*\.)?')
_ENV_END = re.compile(r'\\end\{(?:aligned|cases|gather|equation\*?)\}')
_MATH_END = re.compile(r'(\$\$|\\\]|\\\)|\$)\s*$')


def group_depth(formula):
    depth = 0
    index = 0
    while index < len(formula):
        if formula[index] == '\\':
            index += 2 if index + 1 < len(formula) else 1
            continue
        if formula[index] == '{':
            depth += 1
        elif formula[index] == '}':
            depth -= 1
            if depth < 0:
                return depth
        index += 1
    return depth


def delimiter_count(formula, name):
    return len(re.findall(r'\\' + name + r'(?![a-zA-Z])', formula))


def math_issues(text):
    issues = []
    for match in MATH_REGION.finditer(text):
        formula = match.group(0)
        line = text[:match.start()].count('\n') + 1
        depth = group_depth(formula)
        left = delimiter_count(formula, 'left')
        right = delimiter_count(formula, 'right')
        if depth != 0:
            issues.append({'type': 'unbalanced_group', 'depth': depth, 'line': line, 'formula': formula})
        if left != right:
            issues.append({
                'type': 'unbalanced_left_right', 'left': left, 'right': right, 'line': line, 'formula': formula,
            })
    return issues


def _strip_excess_delimiter(formula, pattern, count):
    matches = list(pattern.finditer(formula))
    dots = [match for match in matches if match.group(1)]
    others = [match for match in matches if not match.group(1)]
    targets = (dots[::-1] + others[::-1])[:count]
    targets.sort(key=lambda match: match.start(), reverse=True)
    repaired = formula
    for match in targets:
        repaired = repaired[:match.start()] + repaired[match.end():]
    return repaired


def _balance_groups(formula):
    out = []
    depth = 0
    index = 0
    while index < len(formula):
        char = formula[index]
        if char == '\\' and index + 1 < len(formula):
            out.append(formula[index:index + 2])
            index += 2
            continue
        if char == '{':
            depth += 1
            out.append(char)
        elif char == '}':
            if depth > 0:
                depth -= 1
                out.append(char)
        else:
            out.append(char)
        index += 1
    repaired = ''.join(out)
    if depth > 0:
        env_end = list(_ENV_END.finditer(repaired))
        if env_end:
            insert_at = env_end[-1].start()
        else:
            math_end = _MATH_END.search(repaired)
            insert_at = math_end.start() if math_end else len(repaired)
        repaired = repaired[:insert_at] + ('}' * depth) + repaired[insert_at:]
    return repaired


def repair_math(formula):
    if not math_issues(formula):
        return formula
    repaired = formula
    left = delimiter_count(repaired, 'left')
    right = delimiter_count(repaired, 'right')
    if left > right:
        repaired = _strip_excess_delimiter(repaired, _LEFT_TOKEN, left - right)
    elif right > left:
        repaired = _strip_excess_delimiter(repaired, _RIGHT_TOKEN, right - left)
    if group_depth(repaired) != 0:
        repaired = _balance_groups(repaired)
    return repaired if not math_issues(repaired) else formula


def repair_math_in_text(text):
    return MATH_REGION.sub(lambda match: repair_math(match.group(0)), text)


def select_formula(text):
    text = strip_grounding(text)
    regions = [match.group(0) for match in MATH_REGION.finditer(text)]
    if len(regions) != 1 or math_issues(regions[0]):
        return None
    return regions[0]


def formula_jobs(candidates):
    jobs = []
    seen = set()
    for page in candidates:
        for issue in page.get('issues', []):
            if issue.get('type') not in FORMULA_TYPES or 'image' not in issue or 'equation' not in issue:
                continue
            key = (page['page'], issue['equation'])
            if key in seen:
                continue
            seen.add(key)
            jobs.append((page['page'], issue))
    return jobs
