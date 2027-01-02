#!/usr/bin/env python3
"""Call-centric, inline-expanding structured code visualizer for REED.

Builds a file-agnostic invocation model directly from the Swift AST and renders
a minimalist interactive explorer (DRACON vertical happy-path spine + Railway
right-side Error Rail + Brett Victor inline recursive call expansion + 3-level
semantic zoom).

    python3 arch/explorer.py
"""

from __future__ import annotations

import json
from pathlib import Path
import re
import sys

ARCH_DIR = Path(__file__).resolve().parent
ROOT = ARCH_DIR.parent
if str(ARCH_DIR) not in sys.path:
    sys.path.insert(0, str(ARCH_DIR))

from grammar import CHANNEL_FAMILIES, classify_statement
from swift_ast import FuncDecl, SwiftFileIR, TypeDecl, discover_swift_files, parse_swift_files

CALL_EXPR_RE = re.compile(
    r"(?:(?P<recv>[A-Za-z_][A-Za-z0-9_]*)\s*\.\s*)?(?P<name>[a-z_][A-Za-z0-9_]*)\s*\("
)
SWIFT_KEYWORDS = frozenset(
    {
        "if",
        "guard",
        "while",
        "for",
        "switch",
        "catch",
        "return",
        "throw",
        "do",
        "else",
        "case",
        "let",
        "var",
        "func",
        "init",
        "defer",
        "repeat",
        "where",
        "as",
        "is",
        "try",
        "await",
        "print",
        "min",
        "max",
        "abs",
        "zip",
        "map",
        "compactMap",
        "flatMap",
        "filter",
        "sorted",
        "contains",
        "first",
        "last",
        "append",
        "insert",
        "remove",
        "removeAll",
        "count",
        "isEmpty",
        "joined",
        "split",
        "prefix",
        "suffix",
        "enumerated",
        "reversed",
        "reduce",
        "forEach",
        "index",
        "firstIndex",
    }
)

EFFECT_PATTERNS: list[tuple[str, str, re.Pattern[str]]] = [
    ("HTTP", "network", re.compile(r"\bURLSession\b|\bauthorizedRequest\b|\bdecoded\b|\bdownloadedFile\b")),
    ("Disk", "filesystem", re.compile(r"\bFileManager\b|\bCoordinatedFileIO\b|\bPosixStatScanner\b|\bCloudFolder\b|\bData\(contentsOf:")),
    ("SQLite", "database", re.compile(r"\bsqlite3_\w+\b|\bFullTextDatabase\b")),
    ("Keychain", "keychain", re.compile(r"\bSecItem\w+\b|\bKeychain")),
    ("Defaults", "defaults", re.compile(r"\bUserDefaults\b|\bAppStorage\b|\bPreferenceStore\b")),
    ("Audio/Video", "media", re.compile(r"\bAVPlayer\b|\bAVAudioPlayer\b|\bAVAudioSession\b|\bAVAsset")),
    ("WebView", "webview", re.compile(r"\bWKWebView\b")),
    ("Clipboard", "desktop_ui", re.compile(r"\bUIPasteboard\b|\bNSPasteboard\b|\bNSWorkspace\b|\bClipboardAdapter\b")),
    ("Process", "process", re.compile(r"\bProcess\b|\bSMAppService\b|\bServerProcessAdapter\b")),
    ("Sleep/Timer", "async", re.compile(r"\bTask\.sleep\b|\bLatestTask\b|\bTask\.yield\b")),
]

FEATURED_ENTRIES: list[dict[str, str]] = [
    {
        "title": "Poll Server Job",
        "subtitle": "ServerPort.finished — retry & reconnect rail",
        "fn": "ServerPort.finished",
        "category": "Network & Sync",
    },
    {
        "title": "Sync Library",
        "subtitle": "LibraryModel.syncWithOtherDevices",
        "fn": "LibraryModel.syncWithOtherDevices",
        "category": "Network & Sync",
    },
    {
        "title": "Run Folder Sync",
        "subtitle": "LibraryModel.runSync",
        "fn": "LibraryModel.runSync",
        "category": "Network & Sync",
    },
    {
        "title": "Apply Library Change",
        "subtitle": "LibraryModel.apply",
        "fn": "LibraryModel.apply",
        "category": "Core State",
    },
    {
        "title": "Open Article / Video",
        "subtitle": "ArticleLoadRunner.loadWithResume",
        "fn": "ArticleLoadRunner.loadWithResume",
        "category": "Reading",
    },
    {
        "title": "Reader Action Dispatch",
        "subtitle": "ReaderCoordinator.send",
        "fn": "ReaderCoordinator.send",
        "category": "Reading",
    },
    {
        "title": "Reader State Transition",
        "subtitle": "global.readerReduce",
        "fn": "global.readerReduce",
        "category": "Reading",
    },
    {
        "title": "Streaming Search",
        "subtitle": "SearchExecutionRunner.run",
        "fn": "SearchExecutionRunner.run",
        "category": "Search",
    },
    {
        "title": "Audio Narration",
        "subtitle": "AudioNarrationPlayer.loadAndPlay",
        "fn": "AudioNarrationPlayer.loadAndPlay",
        "category": "Media",
    },
    {
        "title": "Share Extension Drop",
        "subtitle": "ShareDropOrchestrator.handle",
        "fn": "ShareDropOrchestrator.handle",
        "category": "Entry Points",
    },
    {
        "title": "Companion Refresh",
        "subtitle": "ServerCoordinator.refresh",
        "fn": "ServerCoordinator.refresh",
        "category": "Companion",
    },
]


def _detect_effects(text: str) -> list[dict[str, str]]:
    found: list[dict[str, str]] = []
    seen: set[str] = set()
    if "await " in text:
        found.append({"label": "await", "kind": "async"})
        seen.add("await")
    if "throw " in text:
        found.append({"label": "throws", "kind": "error"})
        seen.add("throws")
    for label, kind, pattern in EFFECT_PATTERNS:
        if label not in seen and pattern.search(text):
            found.append({"label": label, "kind": kind})
            seen.add(label)
    return found


def _extract_signature(lines: list[str], start_line: int) -> tuple[str, str]:
    """Return (params_text, return_text) from a Swift func header."""
    header_parts: list[str] = []
    for line in lines[start_line - 1 : min(len(lines), start_line + 12)]:
        header_parts.append(line.strip())
        if "{" in line:
            break
    header = " ".join(header_parts)
    header = header.split("{", 1)[0].strip()
    paren_start = header.find("(")
    if paren_start == -1:
        return "", ""
    depth = 0
    paren_end = -1
    for i in range(paren_start, len(header)):
        ch = header[i]
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                paren_end = i
                break
    if paren_end == -1:
        return "", ""
    params = re.sub(r"\s+", " ", header[paren_start + 1 : paren_end]).strip()
    tail = header[paren_end + 1 :].strip()
    return params, tail


def _find_body_bounds(lines: list[str], start_line: int, end_line: int) -> tuple[int, int]:
    """Find the 0-based index of the opening '{' line and closing '}' line."""
    open_idx = start_line - 1
    for i in range(start_line - 1, min(end_line, len(lines))):
        if "{" in lines[i]:
            open_idx = i
            break
    close_idx = min(end_line - 1, len(lines) - 1)
    return open_idx, close_idx


def _extract_call_candidates(line: str) -> list[tuple[str | None, str]]:
    results: list[tuple[str | None, str]] = []
    for m in CALL_EXPR_RE.finditer(line):
        name = m.group("name")
        recv = m.group("recv")
        if name in SWIFT_KEYWORDS:
            continue
        results.append((recv, name))
    return results


def _resolve_call_target(
    recv: str | None,
    name: str,
    owner: str,
    var_types: dict[str, str],
    fn_index: dict[str, dict],
    by_short_name: dict[str, list[str]],
    protocol_impls: dict[str, set[str]],
) -> str | None:
    # 1. Exact self / same owner (prefer concrete protocol conformer over empty protocol stub)
    if recv in (None, "self", "Self"):
        candidate = f"{owner}.{name}"
        if candidate in fn_index:
            meta = fn_index[candidate]
            if meta.get("role") == "Contract" and meta.get("_lines", 2) <= 2:
                conformers = [
                    f"{impl}.{name}"
                    for impl in sorted(protocol_impls.get(owner, ()))
                    if f"{impl}.{name}" in fn_index
                ]
                if len(conformers) == 1:
                    return conformers[0]
            return candidate
        global_cand = f"global.{name}"
        if global_cand in fn_index:
            return global_cand
    # 2. Receiver is an explicit TypeName (e.g. ArticleLoadRunner.load)
    if recv and f"{recv}.{name}" in fn_index:
        return f"{recv}.{name}"
    # 3. Receiver is a known typed local/property (e.g. schedule -> PollSchedule)
    if recv and recv in var_types:
        typed_cand = f"{var_types[recv]}.{name}"
        if typed_cand in fn_index:
            return typed_cand
    # 4. Unique short name across the project
    matches = by_short_name.get(name, [])
    if len(matches) == 1:
        return matches[0]
    # 5. Match receiver name fuzzily against owner name (e.g. library -> LibraryModel, sync -> LibrarySync, port -> ServerClient)
    if recv:
        rlow = recv.lower()
        scored = [
            fq for fq in matches
            if rlow in fq.split(".", 1)[0].lower()
        ]
        if len(scored) == 1:
            return scored[0]
        if recv == "port":
            port_matches = [fq for fq in matches if "Client" in fq or "Adapter" in fq or "Port" in fq]
            if port_matches:
                return port_matches[0]
    return None


def _collect_var_types(
    params_text: str,
    body_lines: list[str],
    owner_props: dict[str, str],
    known_types: set[str],
) -> dict[str, str]:
    mapping: dict[str, str] = dict(owner_props)
    # Parse params: "foo: Bar" or "_ job: ServerJob"
    for m in re.finditer(r"([a-z_][A-Za-z0-9_]*)\s*:\s*(?:any\s+|some\s+|inout\s+)?([A-Z][A-Za-z0-9_]*)", params_text):
        if m.group(2) in known_types:
            mapping[m.group(1)] = m.group(2)
    # Parse local initializations: "var schedule = PollSchedule(...)" or "let x: Foo = ..."
    for line in body_lines:
        s = line.strip()
        m1 = re.match(r"(?:let|var)\s+([a-z_][A-Za-z0-9_]*)\s*:\s*(?:any\s+|some\s+)?([A-Z][A-Za-z0-9_]*)", s)
        if m1 and m1.group(2) in known_types:
            mapping[m1.group(1)] = m1.group(2)
            continue
        m2 = re.match(r"(?:let|var)\s+([a-z_][A-Za-z0-9_]*)\s*=\s*(?:try\s+)?(?:await\s+)?([A-Z][A-Za-z0-9_]*)\s*\(", s)
        if m2 and m2.group(2) in known_types:
            mapping[m2.group(1)] = m2.group(2)
    return mapping


def _parse_block_steps(
    lines: list[str],
    base_line_no: int,
    owner: str,
    var_types: dict[str, str],
    fn_index: dict[str, dict],
    by_short_name: dict[str, list[str]],
    protocol_impls: dict[str, set[str]],
    self_fq: str,
) -> list[dict]:
    """Parse indented Swift lines inside a function body into DRACON/Railway structured blocks."""
    steps: list[dict] = []
    i = 0
    n = len(lines)

    def collect_braced(start_idx: int) -> tuple[str, list[str], int]:
        header = lines[start_idx].strip()
        effective = header.lstrip("}").strip()
        depth = effective.count("{") - effective.count("}")
        idx = start_idx + 1
        while depth <= 0 and idx < n and "{" not in effective:
            part = lines[idx].strip()
            header += " " + part
            effective += " " + part
            depth = effective.count("{") - effective.count("}")
            idx += 1
        inner: list[str] = []
        while idx < n and depth > 0:
            cur = lines[idx]
            cur_s = cur.strip()
            if depth == 1 and cur_s.startswith("}"):
                break
            next_depth = depth + cur_s.count("{") - cur_s.count("}")
            if next_depth <= 0:
                break
            inner.append(cur)
            depth = next_depth
            idx += 1
        return header, inner, idx

    while i < n:
        raw = lines[i]
        s = raw.strip()
        if not s or s in {"{", "}"}:
            i += 1
            continue

        # 1. do { ... } catch ... { ... } -> Railway block!
        if s == "do {" or s.startswith("do {"):
            _, do_body, close_i = collect_braced(i)
            do_steps = _parse_block_steps(
                do_body, base_line_no + i + 1, owner, var_types, fn_index, by_short_name, protocol_impls, self_fq
            )
            catches: list[dict] = []
            cur_i = close_i
            while cur_i < n and lines[cur_i].strip().startswith("} catch"):
                c_head, c_body, c_close = collect_braced(cur_i)
                cond = c_head.lstrip("}").strip()
                cond = cond.rstrip("{").strip()
                c_calls = [
                    _resolve_call_target(r, nm, owner, var_types, fn_index, by_short_name, protocol_impls)
                    for r, nm in _extract_call_candidates(cond)
                ]
                cond_target = next((t for t in c_calls if t and t != self_fq), None)
                c_steps = _parse_block_steps(
                    c_body, base_line_no + cur_i + 1, owner, var_types, fn_index, by_short_name, protocol_impls, self_fq
                )
                catches.append(
                    {
                        "condition": cond,
                        "condition_target": cond_target,
                        "line": base_line_no + cur_i,
                        "steps": c_steps,
                        "effects": _detect_effects("\n".join(c_body)),
                    }
                )
                cur_i = c_close
            steps.append(
                {
                    "kind": "try_catch",
                    "line": base_line_no + i,
                    "steps": do_steps,
                    "catches": catches,
                }
            )
            i = cur_i + 1
            continue

        # 2. while / for loop
        if s.startswith(("while ", "for ")) and "{" in s:
            head, body, close_i = collect_braced(i)
            cond = head.rstrip("{").strip()
            steps.append(
                {
                    "kind": "loop",
                    "label": cond,
                    "line": base_line_no + i,
                    "steps": _parse_block_steps(
                        body, base_line_no + i + 1, owner, var_types, fn_index, by_short_name, protocol_impls, self_fq
                    ),
                }
            )
            i = close_i + 1
            continue

        # 3. guard ... else { early exit rail }
        if s.startswith("guard "):
            head, body, close_i = collect_braced(i)
            cond = head.split("else", 1)[0].strip()
            steps.append(
                {
                    "kind": "guard_rail",
                    "condition": cond,
                    "line": base_line_no + i,
                    "exit_steps": _parse_block_steps(
                        body, base_line_no + i + 1, owner, var_types, fn_index, by_short_name, protocol_impls, self_fq
                    ),
                    "code": "\n".join(lines[i : min(close_i + 1, n)]),
                }
            )
            i = close_i + 1
            continue

        # 4. if ... { ... } else { ... }
        if s.startswith("if ") and not s.startswith("if let ") and "{" in s or (s.startswith("if let ") and "{" in s):
            head, body, close_i = collect_braced(i)
            cond = head.rstrip("{").strip()
            branches = [
                {
                    "label": cond,
                    "line": base_line_no + i,
                    "steps": _parse_block_steps(
                        body, base_line_no + i + 1, owner, var_types, fn_index, by_short_name, protocol_impls, self_fq
                    ),
                }
            ]
            cur_i = close_i
            while cur_i < n and lines[cur_i].strip().startswith("} else"):
                e_head, e_body, e_close = collect_braced(cur_i)
                e_label = e_head.lstrip("}").strip().rstrip("{").strip()
                branches.append(
                    {
                        "label": e_label,
                        "line": base_line_no + cur_i,
                        "steps": _parse_block_steps(
                            e_body, base_line_no + cur_i + 1, owner, var_types, fn_index, by_short_name, protocol_impls, self_fq
                        ),
                    }
                )
                cur_i = e_close
            steps.append(
                {
                    "kind": "branch",
                    "line": base_line_no + i,
                    "branches": branches,
                }
            )
            i = cur_i + 1
            continue

        # 5. switch ... { case ... }
        if s.startswith("switch ") and "{" in s:
            head, body, close_i = collect_braced(i)
            cases: list[dict] = []
            cur_case_label: str | None = None
            cur_case_lines: list[str] = []
            cur_case_line = base_line_no + i + 1
            for offset, bline in enumerate(body):
                bs = bline.strip()
                if bs.startswith(("case ", "default:")):
                    if cur_case_label is not None:
                        cases.append(
                            {
                                "label": cur_case_label,
                                "line": cur_case_line,
                                "steps": _parse_block_steps(
                                    cur_case_lines, cur_case_line, owner, var_types, fn_index, by_short_name, protocol_impls, self_fq
                                ),
                            }
                        )
                    cur_case_label = bs.rstrip(":")
                    cur_case_lines = []
                    cur_case_line = base_line_no + i + 1 + offset + 1
                else:
                    cur_case_lines.append(bline)
            if cur_case_label is not None:
                cases.append(
                    {
                        "label": cur_case_label,
                        "line": cur_case_line,
                        "steps": _parse_block_steps(
                            cur_case_lines, cur_case_line, owner, var_types, fn_index, by_short_name, protocol_impls, self_fq
                        ),
                    }
                )
            steps.append(
                {
                    "kind": "switch",
                    "label": head.rstrip("{").strip(),
                    "line": base_line_no + i,
                    "cases": cases,
                }
            )
            i = close_i + 1
            continue

        # 6. Regular statement (may span multiple lines for balanced parens/braces)
        stmt_lines = [raw]
        paren_bal = s.count("(") - s.count(")")
        brace_bal = s.count("{") - s.count("}")
        j = i + 1
        while j < n and (paren_bal > 0 or brace_bal > 0):
            nxt = lines[j]
            ns = nxt.strip()
            stmt_lines.append(nxt)
            paren_bal += ns.count("(") - ns.count(")")
            brace_bal += ns.count("{") - ns.count("}")
            j += 1

        code_text = "\n".join(line.rstrip() for line in stmt_lines)
        compact = re.sub(r"\s+", " ", " ".join(l.strip() for l in stmt_lines)).strip()
        stmt_kind = classify_statement(s)
        effects = _detect_effects(code_text)

        resolved_calls: list[dict[str, str]] = []
        seen_targets: set[str] = set()
        for recv, nm in _extract_call_candidates(compact):
            target = _resolve_call_target(recv, nm, owner, var_types, fn_index, by_short_name, protocol_impls)
            if target and target != self_fq and target not in seen_targets:
                seen_targets.add(target)
                t_meta = fn_index[target]
                resolved_calls.append(
                    {
                        "target": target,
                        "owner": t_meta["owner"],
                        "role": t_meta["role"],
                        "short": t_meta["short"],
                        "async": t_meta["async"],
                    }
                )

        steps.append(
            {
                "kind": "statement",
                "stmt_kind": stmt_kind,
                "line": base_line_no + i,
                "summary": compact if len(compact) <= 110 else compact[:107] + "…",
                "code": code_text,
                "effects": effects,
                "calls": resolved_calls,
            }
        )
        i = j

    return steps


def build_explorer_model(swift_files: list[SwiftFileIR], manifest: dict) -> dict:
    # 1. Index all types & their property types + roles
    type_roles: dict[str, str] = {}
    type_modules: dict[str, str] = {}
    owner_props: dict[str, dict[str, str]] = {}
    protocol_impls: dict[str, set[str]] = {}
    known_types: set[str] = set()

    for f in swift_files:
        for t in f.types:
            known_types.add(t.name)
            type_roles[t.name] = t.role
            type_modules[t.name] = f.module
            for proto in t.inherits:
                protocol_impls.setdefault(proto, set()).add(t.name)
            prop_map = owner_props.setdefault(t.name, {})
            for p in t.properties:
                m = re.search(r":\s*(?:any\s+|some\s+)?([A-Z][A-Za-z0-9_]*)", p.type_text)
                if m:
                    prop_map[p.name] = m.group(1)
                else:
                    m2 = re.search(r"=\s*([A-Z][A-Za-z0-9_]*)\s*\(", p.type_text)
                    if m2:
                        prop_map[p.name] = m2.group(1)

    # 2. Index every callable function (owner.shortName)
    fn_index: dict[str, dict] = {}
    by_short_name: dict[str, list[str]] = {}
    raw_entries: list[tuple[str, str, str, str, SwiftFileIR, FuncDecl]] = []

    def register(owner: str, role: str, module: str, f: SwiftFileIR, fn: FuncDecl) -> None:
        if fn.end_line < fn.line or not f.raw_lines:
            return
        short = fn.name.split("(")[0]
        if short in {"init", "deinit"}:
            return
        fq = f"{owner}.{short}"
        # Prefer richer/non-protocol-stub implementation when overloaded
        body_len = fn.end_line - fn.line + 1
        if fq in fn_index and fn_index[fq]["_lines"] >= body_len:
            return
        params, tail = _extract_signature(f.raw_lines, fn.line)
        slice_text = "\n".join(f.raw_lines[fn.line - 1 : fn.end_line])
        fn_index[fq] = {
            "id": fq,
            "owner": owner,
            "short": short,
            "role": role,
            "module": module,
            "params": params,
            "returns": tail,
            "async": fn.has_async,
            "throws": "throws" in tail,
            "effects": _detect_effects(slice_text),
            "file": f.path,
            "line": fn.line,
            "_lines": body_len,
        }
        raw_entries.append((fq, owner, role, module, f, fn))

    for f in swift_files:
        for t in f.types:
            for m in t.methods:
                register(t.name, t.role, f.module, f, m)
        for ext in f.extensions:
            role = ext.resolved_role if ext.resolved_role != "External" else type_roles.get(ext.target_name, "Algorithm")
            for m in ext.methods:
                register(ext.target_name, role, f.module, f, m)
        for fn in f.free_funcs:
            role = "Reducer" if "Reduce" in fn.name else "Algorithm"
            register("global", role, f.module, f, fn)

    for fq, meta in fn_index.items():
        by_short_name.setdefault(meta["short"], []).append(fq)

    # 3. Parse structured step trees for every indexed function
    seen_fq: set[str] = set()
    for fq, owner, role, module, f, fn in reversed(raw_entries):
        if fq in seen_fq or fn_index[fq]["line"] != fn.line or fn_index[fq]["file"] != f.path:
            continue
        seen_fq.add(fq)
        open_idx, close_idx = _find_body_bounds(f.raw_lines, fn.line, fn.end_line)
        body_lines = f.raw_lines[open_idx + 1 : close_idx]
        var_types = _collect_var_types(
            fn_index[fq]["params"],
            body_lines,
            owner_props.get(owner, {}),
            known_types,
        )
        fn_index[fq]["steps"] = _parse_block_steps(
            body_lines,
            open_idx + 2,
            owner,
            var_types,
            fn_index,
            by_short_name,
            protocol_impls,
            fq,
        )
        fn_index[fq]["raw_code"] = "\n".join(f.raw_lines[fn.line - 1 : fn.end_line])
        del fn_index[fq]["_lines"]

    # Clean up any entry that missed parsing
    for meta in fn_index.values():
        meta.pop("_lines", None)
        meta.setdefault("steps", [])
        meta.setdefault("raw_code", "")

    entries = [e for e in FEATURED_ENTRIES if e["fn"] in fn_index]
    return {
        "entries": entries,
        "functions": fn_index,
        "stats": {
            "total_functions": len(fn_index),
            "total_types": len(known_types),
        },
    }


def render_explorer_html(model: dict) -> str:
    data_json = json.dumps(model, ensure_ascii=False).replace("</", "<\\/")
    return f"""<!DOCTYPE html>
<html lang="ru">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>REED · Call-Flow Code Explorer</title>
  <style>
    :root {{
      --bg: #fafafa;
      --surface: #ffffff;
      --surface-2: #f3f4f6;
      --border: #e5e7eb;
      --fg: #111827;
      --muted: #6b7280;
      --accent: #dc2626;
      --spine: #d1d5db;
      --rail: #ef4444;
      --rail-bg: rgba(239, 68, 68, 0.055);
      --role-Orchestrator: #2563eb;
      --role-Reducer: #7c3aed;
      --role-Adapter: #d97706;
      --role-Algorithm: #059669;
      --role-View: #db2777;
      --role-Contract: #0891b2;
      --role-Data: #64748b;
      --role-Effector: #4f46e5;
      --role-Selector: #0d9488;
      --mono: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      --sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", Inter, system-ui, sans-serif;
    }}
    @media (prefers-color-scheme: dark) {{
      :root {{
        --bg: #0c0d10;
        --surface: #14161b;
        --surface-2: #1c1f26;
        --border: #262a34;
        --fg: #f3f4f6;
        --muted: #9ca3af;
        --accent: #f87171;
        --spine: #333947;
        --rail: #f87171;
        --rail-bg: rgba(248, 113, 113, 0.08);
      }}
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      background: var(--bg);
      color: var(--fg);
      font-family: var(--sans);
      font-size: 13px;
      line-height: 1.5;
      -webkit-font-smoothing: antialiased;
    }}
    .app {{
      display: grid;
      grid-template-columns: 270px 1fr;
      min-height: 100vh;
    }}
    .sidebar {{
      border-right: 1px solid var(--border);
      background: var(--surface);
      padding: 16px 12px;
      display: flex;
      flex-direction: column;
      gap: 14px;
      position: sticky;
      top: 0;
      height: 100vh;
      overflow-y: auto;
    }}
    .brand {{
      display: flex;
      align-items: center;
      justify-content: space-between;
      padding: 0 6px;
    }}
    .brand h1 {{
      margin: 0;
      font-size: 14px;
      font-weight: 700;
      letter-spacing: -0.01em;
    }}
    .brand span {{
      font-family: var(--mono);
      font-size: 11px;
      color: var(--muted);
    }}
    .search {{
      width: 100%;
      padding: 8px 10px;
      border-radius: 8px;
      border: 1px solid var(--border);
      background: var(--surface-2);
      color: var(--fg);
      font-size: 12px;
      outline: none;
    }}
    .search:focus {{ border-color: var(--role-Orchestrator); }}
    .nav-group {{ display: flex; flex-direction: column; gap: 3px; }}
    .nav-label {{
      font-size: 10px;
      font-weight: 600;
      text-transform: uppercase;
      letter-spacing: 0.06em;
      color: var(--muted);
      padding: 4px 8px 2px;
    }}
    .nav-item {{
      text-align: left;
      border: 1px solid transparent;
      background: transparent;
      color: var(--fg);
      padding: 7px 9px;
      border-radius: 8px;
      cursor: pointer;
      display: flex;
      flex-direction: column;
      gap: 1px;
    }}
    .nav-item:hover {{ background: var(--surface-2); }}
    .nav-item.active {{
      background: var(--surface-2);
      border-color: var(--border);
      font-weight: 600;
    }}
    .nav-item small {{
      font-family: var(--mono);
      font-size: 11px;
      color: var(--muted);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }}
    .main {{
      display: flex;
      flex-direction: column;
      min-width: 0;
    }}
    .topbar {{
      position: sticky;
      top: 0;
      z-index: 10;
      background: var(--bg);
      border-bottom: 1px solid var(--border);
      padding: 12px 24px;
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
    }}
    .zoom-group {{
      display: inline-flex;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 2px;
      gap: 2px;
    }}
    .zoom-btn {{
      border: none;
      background: transparent;
      color: var(--muted);
      font-size: 12px;
      font-weight: 500;
      padding: 5px 10px;
      border-radius: 6px;
      cursor: pointer;
    }}
    .zoom-btn.active {{
      background: var(--fg);
      color: var(--bg);
    }}
    .tool-btn {{
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--fg);
      font-size: 12px;
      padding: 5px 10px;
      border-radius: 7px;
      cursor: pointer;
    }}
    .tool-btn:hover {{ background: var(--surface-2); }}
    .canvas {{
      padding: 24px 28px 64px;
      max-width: 1080px;
      width: 100%;
    }}
    .fn-frame {{
      background: var(--surface);
      border: 1px solid var(--border);
      border-left: 3px solid var(--role-color, var(--role-Orchestrator));
      border-radius: 12px;
      padding: 14px 16px;
      display: flex;
      flex-direction: column;
      gap: 12px;
    }}
    .fn-frame.nested {{
      margin-top: 8px;
      background: var(--bg);
      border-radius: 10px;
      padding: 12px 14px;
    }}
    .fn-head {{
      display: flex;
      flex-wrap: wrap;
      align-items: baseline;
      justify-content: space-between;
      gap: 8px;
      padding-bottom: 10px;
      border-bottom: 1px solid var(--border);
    }}
    .fn-title {{
      display: flex;
      align-items: center;
      gap: 8px;
      flex-wrap: wrap;
    }}
    .fn-name {{
      font-family: var(--mono);
      font-size: 14px;
      font-weight: 700;
    }}
    .role-pill {{
      font-size: 11px;
      font-weight: 600;
      padding: 1px 7px;
      border-radius: 999px;
      color: var(--role-color, var(--fg));
      border: 1px solid color-mix(in srgb, var(--role-color, var(--fg)) 35%, transparent);
      background: color-mix(in srgb, var(--role-color, var(--fg)) 10%, transparent);
    }}
    .io-row {{
      display: flex;
      flex-wrap: wrap;
      gap: 8px;
      font-family: var(--mono);
      font-size: 11.5px;
      color: var(--muted);
    }}
    .io-chip {{
      background: var(--surface-2);
      border: 1px solid var(--border);
      padding: 2px 8px;
      border-radius: 6px;
    }}
    .badge {{
      display: inline-flex;
      align-items: center;
      gap: 4px;
      font-family: var(--mono);
      font-size: 11px;
      padding: 1px 6px;
      border-radius: 5px;
      border: 1px solid var(--border);
      background: var(--surface-2);
      color: var(--muted);
    }}
    .badge.async {{ color: #2563eb; border-color: rgba(37,99,235,0.35); background: rgba(37,99,235,0.08); }}
    .badge.error {{ color: var(--rail); border-color: rgba(239,68,68,0.4); background: var(--rail-bg); }}
    .badge.io {{ color: #d97706; border-color: rgba(217,119,6,0.35); background: rgba(217,119,6,0.08); }}
    .spine {{
      position: relative;
      padding-left: 18px;
      display: flex;
      flex-direction: column;
      gap: 8px;
    }}
    .spine::before {{
      content: "";
      position: absolute;
      left: 5px;
      top: 4px;
      bottom: 4px;
      width: 2px;
      background: var(--spine);
      border-radius: 2px;
    }}
    .step-node {{
      position: relative;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 9px;
      padding: 8px 11px;
    }}
    .step-node::before {{
      content: "";
      position: absolute;
      left: -16px;
      top: 14px;
      width: 8px;
      height: 8px;
      border-radius: 999px;
      background: var(--surface);
      border: 2px solid var(--spine);
    }}
    .step-node.has-await {{
      border-style: dashed;
      border-color: rgba(37, 99, 235, 0.45);
    }}
    .step-node.has-error {{
      border-color: rgba(239, 68, 68, 0.45);
      background: var(--rail-bg);
    }}
    .step-top {{
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      flex-wrap: wrap;
    }}
    .stmt-tag {{
      font-family: var(--mono);
      font-size: 10px;
      font-weight: 600;
      padding: 1px 5px;
      border-radius: 4px;
      background: var(--surface-2);
      color: var(--muted);
    }}
    .code-line {{
      font-family: var(--mono);
      font-size: 12px;
      white-space: pre-wrap;
      word-break: break-word;
      margin: 4px 0 0;
      color: var(--fg);
    }}
    .call-chips {{
      display: flex;
      flex-wrap: wrap;
      gap: 6px;
      margin-top: 6px;
    }}
    .call-btn {{
      display: inline-flex;
      align-items: center;
      gap: 6px;
      border: 1px solid var(--border);
      border-left: 3px solid var(--role-color, var(--role-Algorithm));
      background: var(--surface-2);
      color: var(--fg);
      font-family: var(--mono);
      font-size: 11.5px;
      padding: 4px 9px;
      border-radius: 7px;
      cursor: pointer;
    }}
    .call-btn:hover {{ filter: brightness(0.96); }}
    .call-btn.open {{
      border-color: var(--role-color, var(--role-Algorithm));
    }}
    .railway {{
      display: grid;
      grid-template-columns: minmax(0, 1.35fr) minmax(240px, 1fr);
      gap: 12px;
      align-items: start;
    }}
    .rail-col {{
      border: 1px solid rgba(239, 68, 68, 0.35);
      border-left: 3px solid var(--rail);
      background: var(--rail-bg);
      border-radius: 10px;
      padding: 10px 12px;
      display: flex;
      flex-direction: column;
      gap: 8px;
    }}
    .rail-title {{
      font-family: var(--mono);
      font-size: 11.5px;
      font-weight: 700;
      color: var(--rail);
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 6px;
    }}
    .loop-box, .branch-box {{
      border: 1px solid var(--border);
      border-radius: 10px;
      padding: 10px 12px;
      background: color-mix(in srgb, var(--surface-2) 45%, var(--surface));
      display: flex;
      flex-direction: column;
      gap: 8px;
    }}
    .box-head {{
      font-family: var(--mono);
      font-size: 12px;
      font-weight: 600;
      color: var(--fg);
      display: flex;
      align-items: center;
      gap: 6px;
    }}
    .guard-row {{
      display: grid;
      grid-template-columns: minmax(0, 1.35fr) minmax(220px, 1fr);
      gap: 10px;
      align-items: center;
    }}
    .legend {{
      display: flex;
      flex-wrap: wrap;
      gap: 10px;
      font-size: 11px;
      color: var(--muted);
    }}
    .legend i {{
      display: inline-block;
      width: 8px;
      height: 8px;
      border-radius: 2px;
      margin-right: 4px;
    }}
    @media (max-width: 900px) {{
      .app {{ grid-template-columns: 1fr; }}
      .sidebar {{ position: static; height: auto; border-right: none; border-bottom: 1px solid var(--border); }}
      .railway, .guard-row {{ grid-template-columns: 1fr; }}
    }}
  </style>
</head>
<body>
  <div class="app">
    <aside class="sidebar">
      <div class="brand">
        <h1>REED · Flow</h1>
        <span id="stat-count"></span>
      </div>
      <input id="search" class="search" type="search" placeholder="Найти любую функцию (/)..." />
      <div id="nav-list"></div>
    </aside>

    <main class="main">
      <div class="topbar">
        <div class="zoom-group" role="tablist">
          <button class="zoom-btn" data-zoom="1">1 · Смысл</button>
          <button class="zoom-btn active" data-zoom="2">2 · Блоки + код</button>
          <button class="zoom-btn" data-zoom="3">3 · Построчный аудит</button>
        </div>
        <div style="display:flex;gap:8px;align-items:center;">
          <button class="tool-btn" id="btn-expand">Раскрыть вызовы (E)</button>
          <button class="tool-btn" id="btn-collapse">Свернуть (C)</button>
        </div>
      </div>
      <div class="canvas">
        <div id="flow-root"></div>
      </div>
    </main>
  </div>

  <script>
    const MODEL = {data_json};
    let activeFn = (MODEL.entries[0] && MODEL.entries[0].fn) || Object.keys(MODEL.functions)[0];
    let zoom = 2;
    let expandedPaths = new Set();

    const ROLE_COLORS = {{
      Orchestrator: "var(--role-Orchestrator)",
      Reducer: "var(--role-Reducer)",
      Adapter: "var(--role-Adapter)",
      Algorithm: "var(--role-Algorithm)",
      View: "var(--role-View)",
      Contract: "var(--role-Contract)",
      Data: "var(--role-Data)",
      Effector: "var(--role-Effector)",
      Selector: "var(--role-Selector)",
    }};

    function esc(s) {{
      return String(s ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
    }}

    function effectBadge(e) {{
      const cls = e.kind === "async" ? "async" : e.kind === "error" ? "error" : "io";
      const icon = e.kind === "async" ? "⟳" : e.kind === "error" ? "✕" : "◆";
      return `<span class="badge ${{cls}}">${{icon}} ${{esc(e.label)}}</span>`;
    }}

    function renderCallButton(call, pathKey) {{
      const isOpen = expandedPaths.has(pathKey);
      const color = ROLE_COLORS[call.role] || "var(--role-Algorithm)";
      const arrow = isOpen ? "▾" : "▸";
      const asyncTag = call.async ? " ⟳" : "";
      let html = `<button class="call-btn ${{isOpen ? "open" : ""}}" style="--role-color:${{color}}" data-expand="${{esc(pathKey)}}" data-target="${{esc(call.target)}}">` +
        `<span>${{arrow}}</span><strong>${{esc(call.owner)}}.${{esc(call.short)}}</strong>` +
        `<span style="color:var(--muted)">${{esc(call.role)}}${{asyncTag}}</span></button>`;
      if (isOpen && MODEL.functions[call.target]) {{
        html += renderFunctionFrame(MODEL.functions[call.target], pathKey, true);
      }}
      return html;
    }}

    function renderSteps(steps, prefixPath) {{
      if (!steps || !steps.length) return `<div style="color:var(--muted);font-size:12px;">(нет шагов)</div>`;
      const items = [];
      steps.forEach((step, idx) => {{
        const p = `${{prefixPath}}/${{idx}}`;
        if (step.kind === "try_catch") {{
          const doHtml = `<div class="spine">${{renderSteps(step.steps, p + "/do")}}</div>`;
          const catchHtml = step.catches.map((c, ci) => {{
            const cPath = `${{p}}/catch${{ci}}`;
            const condCall = c.condition_target && MODEL.functions[c.condition_target]
              ? renderCallButton({{
                  target: c.condition_target,
                  owner: MODEL.functions[c.condition_target].owner,
                  role: MODEL.functions[c.condition_target].role,
                  short: MODEL.functions[c.condition_target].short,
                  async: MODEL.functions[c.condition_target].async,
                }}, cPath + "/cond")
              : "";
            return `<div class="rail-col">` +
              `<div class="rail-title"><span>✕ ${{esc(c.condition)}}</span><span>Error Rail</span></div>` +
              (condCall ? `<div>${{condCall}}</div>` : "") +
              `<div class="spine">${{renderSteps(c.steps, cPath)}}</div>` +
              `</div>`;
          }}).join("");
          items.push(`<div class="railway"><div class="branch-box"><div class="box-head">do · счастливый путь</div>${{doHtml}}</div><div style="display:flex;flex-direction:column;gap:8px;">${{catchHtml}}</div></div>`);
        }} else if (step.kind === "loop") {{
          items.push(`<div class="loop-box"><div class="box-head">↻ ${{esc(step.label)}}</div><div class="spine">${{renderSteps(step.steps, p + "/loop")}}</div></div>`);
        }} else if (step.kind === "guard_rail") {{
          items.push(`<div class="guard-row">` +
            `<div class="step-node"><div class="step-top"><span class="stmt-tag">GUARD</span><span class="code-line" style="margin:0">${{esc(step.condition)}}</span></div></div>` +
            `<div class="rail-col"><div class="rail-title"><span>↳ else · ранний выход</span></div><div class="spine">${{renderSteps(step.exit_steps, p + "/else")}}</div></div>` +
            `</div>`);
        }} else if (step.kind === "branch") {{
          const cols = step.branches.map((b, bi) =>
            `<div class="branch-box"><div class="box-head">◇ ${{esc(b.label)}}</div><div class="spine">${{renderSteps(b.steps, p + "/b" + bi)}}</div></div>`
          ).join("");
          items.push(`<div style="display:flex;flex-direction:column;gap:8px;">${{cols}}</div>`);
        }} else if (step.kind === "switch") {{
          const casesHtml = step.cases.map((c, ci) =>
            `<div class="branch-box"><div class="box-head">◈ ${{esc(c.label)}}</div><div class="spine">${{renderSteps(c.steps, p + "/c" + ci)}}</div></div>`
          ).join("");
          items.push(`<div class="loop-box"><div class="box-head">◇ ${{esc(step.label)}}</div>${{casesHtml}}</div>`);
        }} else if (step.kind === "statement") {{
          const hasCalls = step.calls && step.calls.length > 0;
          const hasEffects = step.effects && step.effects.length > 0;
          if (zoom === 1 && !hasCalls && !hasEffects && step.stmt_kind !== "RETURN" && step.stmt_kind !== "ERROR_RAIL") {{
            return;
          }}
          const isAwait = step.effects.some(e => e.kind === "async");
          const isErr = step.stmt_kind === "ERROR_RAIL" || step.effects.some(e => e.kind === "error");
          const badges = step.effects.map(effectBadge).join(" ");
          const tag = zoom === 3 ? `<span class="stmt-tag">${{esc(step.stmt_kind)}} · L${{step.line}}</span>` : "";
          const codeHtml = zoom === 1
            ? (hasCalls ? "" : `<div class="code-line">${{esc(step.summary)}}</div>`)
            : `<pre class="code-line">${{esc(zoom === 3 ? step.code : step.summary)}}</pre>`;
          const callsHtml = hasCalls
            ? `<div class="call-chips">${{step.calls.map((c, ci) => renderCallButton(c, `${{p}}/call${{ci}}:${{c.target}}`)).join("")}}</div>`
            : "";
          items.push(
            `<div class="step-node ${{isAwait ? "has-await" : ""}} ${{isErr ? "has-error" : ""}}">` +
            `<div class="step-top"><div style="display:flex;gap:6px;align-items:center;">${{tag}}${{badges}}</div></div>` +
            `${{codeHtml}}${{callsHtml}}</div>`
          );
        }}
      }});
      return items.join("");
    }}

    function renderFunctionFrame(fn, pathKey, isNested) {{
      const color = ROLE_COLORS[fn.role] || "var(--role-Orchestrator)";
      const effs = (fn.effects || []).map(effectBadge).join(" ");
      const paramsChip = fn.params ? `<span class="io-chip">in: ${{esc(fn.params)}}</span>` : `<span class="io-chip">in: ()</span>`;
      const retChip = fn.returns ? `<span class="io-chip">out: ${{esc(fn.returns)}}</span>` : `<span class="io-chip">out: Void</span>`;
      return `<section class="fn-frame ${{isNested ? "nested" : ""}}" style="--role-color:${{color}}">` +
        `<div class="fn-head">` +
          `<div class="fn-title">` +
            `<span class="fn-name">${{esc(fn.owner)}}.${{esc(fn.short)}}</span>` +
            `<span class="role-pill" style="--role-color:${{color}}">${{esc(fn.role)}}</span>` +
            `${{effs}}` +
          `</div>` +
          `<div class="io-row">${{paramsChip}}${{retChip}}</div>` +
        `</div>` +
        `<div class="spine">${{renderSteps(fn.steps, pathKey)}}</div>` +
      `</section>`;
    }}

    function renderNav(filterText = "") {{
      const q = filterText.trim().toLowerCase();
      const nav = document.getElementById("nav-list");
      if (!q) {{
        const groups = {{}};
        MODEL.entries.forEach(e => {{
          (groups[e.category] ||= []).push(e);
        }});
        nav.innerHTML = Object.entries(groups).map(([cat, list]) =>
          `<div class="nav-group"><div class="nav-label">${{esc(cat)}}</div>` +
          list.map(e =>
            `<button class="nav-item ${{e.fn === activeFn ? "active" : ""}}" data-fn="${{esc(e.fn)}}">` +
            `<span>${{esc(e.title)}}</span><small>${{esc(e.subtitle)}}</small></button>`
          ).join("") + `</div>`
        ).join("");
      }} else {{
        const hits = Object.values(MODEL.functions)
          .filter(fn => fn.id.toLowerCase().includes(q) || fn.role.toLowerCase().includes(q))
          .slice(0, 40);
        nav.innerHTML = `<div class="nav-group"><div class="nav-label">Функции (${{hits.length}})</div>` +
          hits.map(fn =>
            `<button class="nav-item ${{fn.id === activeFn ? "active" : ""}}" data-fn="${{esc(fn.id)}}">` +
            `<span>${{esc(fn.owner)}}.${{esc(fn.short)}}</span><small>${{esc(fn.role)}} · ${{esc(fn.module)}}</small></button>`
          ).join("") + `</div>`;
      }}
    }}

    function renderMain() {{
      const fn = MODEL.functions[activeFn];
      const root = document.getElementById("flow-root");
      if (!fn) {{ root.innerHTML = "<p>Функция не найдена.</p>"; return; }}
      root.innerHTML = renderFunctionFrame(fn, "root", false);
    }}

    function collectFirstLevelCalls(steps, prefixPath, out) {{
      (steps || []).forEach((s, idx) => {{
        const p = `${{prefixPath}}/${{idx}}`;
        if (s.kind === "statement") {{
          (s.calls || []).forEach((c, ci) => out.push(`${{p}}/call${{ci}}:${{c.target}}`));
        }} else if (s.kind === "try_catch") {{
          collectFirstLevelCalls(s.steps, p + "/do", out);
          s.catches.forEach((c, ci) => {{
            if (c.condition_target) out.push(`${{p}}/catch${{ci}}/cond`);
            collectFirstLevelCalls(c.steps, `${{p}}/catch${{ci}}`, out);
          }});
        }} else if (s.kind === "loop") {{
          collectFirstLevelCalls(s.steps, p + "/loop", out);
        }} else if (s.kind === "guard_rail") {{
          collectFirstLevelCalls(s.exit_steps, p + "/else", out);
        }} else if (s.kind === "branch") {{
          s.branches.forEach((b, bi) => collectFirstLevelCalls(b.steps, `${{p}}/b${{bi}}`, out));
        }} else if (s.kind === "switch") {{
          s.cases.forEach((c, ci) => collectFirstLevelCalls(c.steps, `${{p}}/c${{ci}}`, out));
        }}
      }});
    }}

    document.getElementById("stat-count").textContent = `${{MODEL.stats.total_functions}} fn`;

    document.getElementById("nav-list").addEventListener("click", (e) => {{
      const btn = e.target.closest("[data-fn]");
      if (!btn) return;
      activeFn = btn.dataset.fn;
      expandedPaths = new Set();
      renderNav(document.getElementById("search").value);
      renderMain();
    }});

    document.getElementById("flow-root").addEventListener("click", (e) => {{
      const btn = e.target.closest("[data-expand]");
      if (!btn) return;
      const key = btn.dataset.expand;
      if (expandedPaths.has(key)) expandedPaths.delete(key);
      else expandedPaths.add(key);
      renderMain();
    }});

    document.querySelectorAll(".zoom-btn").forEach((btn) => {{
      btn.addEventListener("click", () => {{
        zoom = Number(btn.dataset.zoom);
        document.querySelectorAll(".zoom-btn").forEach(b => b.classList.toggle("active", Number(b.dataset.zoom) === zoom));
        renderMain();
      }});
    }});

    document.getElementById("btn-expand").addEventListener("click", () => {{
      const fn = MODEL.functions[activeFn];
      if (!fn) return;
      const keys = [];
      collectFirstLevelCalls(fn.steps, "root", keys);
      keys.forEach(k => expandedPaths.add(k));
      renderMain();
    }});

    document.getElementById("btn-collapse").addEventListener("click", () => {{
      expandedPaths.clear();
      renderMain();
    }});

    document.getElementById("search").addEventListener("input", (e) => renderNav(e.target.value));

    window.addEventListener("keydown", (e) => {{
      if (document.activeElement === document.getElementById("search")) return;
      if (e.key === "1" || e.key === "2" || e.key === "3") {{
        zoom = Number(e.key);
        document.querySelectorAll(".zoom-btn").forEach(b => b.classList.toggle("active", Number(b.dataset.zoom) === zoom));
        renderMain();
      }} else if (e.key === "/") {{
        e.preventDefault();
        document.getElementById("search").focus();
      }} else if (e.key.toLowerCase() === "e") {{
        document.getElementById("btn-expand").click();
      }} else if (e.key.toLowerCase() === "c") {{
        document.getElementById("btn-collapse").click();
      }}
    }});

    renderNav();
    renderMain();
  </script>
</body>
</html>
"""


def main() -> int:
    manifest = json.loads((ARCH_DIR / "manifest.json").read_text(encoding="utf-8"))
    swift_ir = parse_swift_files(ROOT, discover_swift_files(ROOT, manifest["swift_roots"]))
    model = build_explorer_model(swift_ir, manifest)
    out_dir = Path.home() / "Library" / "Application Support" / "REED" / "arch"
    out_dir.mkdir(parents=True, exist_ok=True)
    out_html = out_dir / "explorer.html"
    out_html.write_text(render_explorer_html(model), encoding="utf-8")
    print(f"Call-Flow Explorer written to: {out_html} ({model['stats']['total_functions']} functions, {len(model['entries'])} entry flows)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
