#!/usr/bin/env python3
"""Minimal AST-to-block-diagram extractor for REED (Swift + Python).

Separates logistic code (types, protocols, init, wiring, aliases -> hidden into
boxes and edges) from actual thing code (branches, loops, calls, I/O, state/math
-> rendered as collapsible ELK block diagrams).

    python3 arch/diagram.py [--open]
"""

from __future__ import annotations

import ast
from collections import defaultdict
from dataclasses import dataclass, field
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from typing import Any

ARCH_DIR = Path(__file__).resolve().parent
ROOT = ARCH_DIR.parent
if str(ARCH_DIR) not in sys.path:
    sys.path.insert(0, str(ARCH_DIR))

from diagram_ui import render_diagram_html
from python_ast import parse_python_server
from rules import run_audit
from swift_ast import FuncDecl, SwiftFileIR, TypeDecl, discover_swift_files, parse_swift_files

ELK_LOCAL_CANDIDATES = (
    Path.home() / ".agents/active-skills/visualize-codebase/node_modules/elkjs/lib/elk.bundled.js",
    Path.home() / ".agents/skills/coding/visualize-codebase/node_modules/elkjs/lib/elk.bundled.js",
)

SWIFT_CALL_RE = re.compile(
    r"(?:(?P<recv>[A-Za-z_][A-Za-z0-9_]*)\s*\.\s*|(?<![.\w]))(?P<name>[a-z_][A-Za-z0-9_]*)\s*\("
)
SWIFT_STRING_RE = re.compile(r'#+"(?:[^"]|"(?!#))*"#+|"(?:[^"\\]|\\.)*"')
SWIFT_COMMENT_RE = re.compile(r"//[^\n]*|/\*.*?\*/", re.DOTALL)
SWIFT_HTTP_PATH_RE = re.compile(r'authorizedRequest\s*\(\s*path:\s*"([^"]+)"')
SWIFT_HTTP_METHOD_RE = re.compile(r'\.httpMethod\s*=\s*"([A-Z]+)"')

SWIFT_LOGISTIC_FUNCS = frozenset(
    {
        "init",
        "deinit",
        "hash",
        "encode",
        "debugDescription",
        "description",
        "makeBody",
    }
)

SWIFT_NOISE_CALLS = frozenset(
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
        "debugPrint",
        "assertionFailure",
        "precondition",
        "fatalError",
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
        "removeFirst",
        "removeLast",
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
        "lastIndex",
        "allSatisfy",
        "trimmingCharacters",
        "lowercased",
        "uppercased",
        "hasPrefix",
        "hasSuffix",
        "replacingOccurrences",
        "components",
        "setValue",
        "appendPathComponent",
        "deletingLastPathComponent",
        "deletingPathExtension",
        "standardizedFileURL",
        "error",
        "warning",
        "info",
        "notice",
        "debug",
        "fault",
        "seconds",
        "milliseconds",
        "nanoseconds",
        "from",
        "cancel",
        "withAnimation",
    }
)

PYTHON_NOISE_CALLS = frozenset(
    {
        "str",
        "int",
        "float",
        "bool",
        "bytes",
        "list",
        "dict",
        "set",
        "tuple",
        "len",
        "isinstance",
        "issubclass",
        "type",
        "print",
        "enumerate",
        "range",
        "sorted",
        "reversed",
        "min",
        "max",
        "any",
        "all",
        "getattr",
        "setattr",
        "hasattr",
        "super",
        "next",
        "iter",
        "zip",
        "map",
        "filter",
        "sum",
        "repr",
        "id",
        "ord",
        "chr",
        "abs",
        "round",
        "get",
        "append",
        "extend",
        "items",
        "keys",
        "values",
        "copy",
        "pop",
        "update",
        "add",
        "remove",
        "clear",
        "join",
        "split",
        "rsplit",
        "replace",
        "strip",
        "lstrip",
        "rstrip",
        "lower",
        "upper",
        "startswith",
        "endswith",
        "encode",
        "decode",
        "format",
        "hexdigest",
        "hex",
        "model_dump",
        "warning",
        "info",
        "error",
        "debug",
        "exception",
        "Header",
        "Depends",
        "Path",
        "field",
        "Lock",
        "status",
    }
)

SWIFT_IO_PATTERNS: tuple[tuple[str, str, re.Pattern[str]], ...] = (
    ("NET", "HTTP", re.compile(r"\bURLSession\b|\bauthorizedRequest\b|\bdecoded\b|\bdownloadedFile\b|\bsession\.data\b")),
    ("FS", "Disk", re.compile(r"\bFileManager\b|\bCoordinatedFileIO\b|\bPosixStatScanner\b|\bCloudFolder\b|\bData\(contentsOf:|\bwrite\(to:")),
    ("DB", "SQLite", re.compile(r"\bsqlite3_\w+\b|\bFullTextDatabase\b")),
    ("KC", "Keychain", re.compile(r"\bSecItem\w+\b|\bKeychain")),
    ("PREF", "Defaults", re.compile(r"\bUserDefaults\b|\bPreferenceStore\b")),
    ("AV", "Media", re.compile(r"\bAVPlayer\b|\bAVAudioPlayer\b|\bAVAudioSession\b|\bAVAsset\b")),
    ("WEB", "WebView", re.compile(r"\bWKWebView\b")),
    ("PROC", "Process", re.compile(r"\bProcess\b|\bSMAppService\b|\brunProcess\b")),
    ("CLK", "Sleep", re.compile(r"\bTask\.sleep\b")),
)

PYTHON_IO_PATTERNS: tuple[tuple[str, str, re.Pattern[str]], ...] = (
    ("NET", "HTTP", re.compile(r"\bhttpx\b|\bweb\.page\b|\bweb\.rendered\b|\bweb\.browser\b|\bFileResponse\b")),
    ("FS", "Disk", re.compile(r"\.read_text\b|\.write_text\b|\.read_bytes\b|\.write_bytes\b|\bshutil\b|\bwrite_delivery\b|\bwrite_item_folder\b|\bwrite_if_changed\b")),
    ("PROC", "Process", re.compile(r"\bsubprocess\b|\bThreadPoolExecutor\b|\.submit\(")),
)

SWIFT_STATE_ASSIGN_RE = re.compile(
    r"\b(?:state|job\.phase|phase|currentState|mode|status)\s*=\s*(\.[A-Za-z_].*|[A-Za-z_]\w*Reduce\s*\(.*\))$"
)
SWIFT_SEND_RE = re.compile(r"\b(?:send|onStep)\s*\(\s*([^)]+)\)")


@dataclass
class FnEntry:
    id: str
    lang: str
    module: str
    owner: str
    name: str
    file_path: str
    line: int
    end_line: int
    is_async: bool
    is_throws: bool
    signature: str
    source: str
    body_lines: list[str]
    http_route: tuple[str, str] | None = None
    py_node: ast.FunctionDef | ast.AsyncFunctionDef | None = None


def _short(text: str, limit: int = 44) -> str:
    clean = re.sub(r"\s+", " ", text).strip()
    if len(clean) <= limit:
        return clean
    return clean[: limit - 1].rstrip() + "…"


def _strip_comments_and_strings(line: str) -> str:
    masked = SWIFT_COMMENT_RE.sub("", line)
    return SWIFT_STRING_RE.sub('""', masked)


def _brace_delta(line: str) -> int:
    clean = _strip_comments_and_strings(line)
    return clean.count("{") - clean.count("}")


def _extract_swift_body(raw_lines: list[str], start_line: int, end_line: int) -> tuple[str, list[str], str]:
    chunk = raw_lines[max(0, start_line - 1) : min(len(raw_lines), end_line)]
    if not chunk:
        return "", [], ""
    source = "\n".join(chunk)
    sig_parts: list[str] = []
    body_start_idx = len(chunk)
    for idx, line in enumerate(chunk):
        stripped = line.strip()
        if "{" in _strip_comments_and_strings(line):
            before = line.split("{", 1)[0].strip()
            if before:
                sig_parts.append(before)
            body_start_idx = idx + 1
            break
        if stripped:
            sig_parts.append(stripped)
    signature = re.sub(r"\s+", " ", " ".join(sig_parts)).strip()
    body = chunk[body_start_idx:]
    while body and body[-1].strip() in ("}", ""):
        if body[-1].strip() == "}":
            body = body[:-1]
            break
        body = body[:-1]
    return signature, body, source


def _normalize_http_path(raw: str) -> str:
    path = raw.strip()
    if not path.startswith("/"):
        path = "/" + path
    path = path.split("?", 1)[0]
    path = re.sub(r"\\?\([^)]+\)", "{id}", path)
    path = re.sub(r"\{[^}]+\}", "{id}", path)
    return path.rstrip("/") or "/"


def _detect_swift_http_route(source: str) -> tuple[str, str] | None:
    m = SWIFT_HTTP_PATH_RE.search(source)
    if not m:
        return None
    raw_path = m.group(1)
    method_m = SWIFT_HTTP_METHOD_RE.search(source)
    method = method_m.group(1) if method_m else "GET"
    return (method, _normalize_http_path(raw_path))


def _collect_swift_functions(
    swift_files: list[SwiftFileIR],
) -> tuple[dict[str, FnEntry], dict[str, list[str]], dict[str, str]]:
    entries: dict[str, FnEntry] = {}
    by_short: dict[str, list[str]] = defaultdict(list)
    protocol_impls: dict[str, str] = {}

    protocols: set[str] = set()
    for f in swift_files:
        for t in f.types:
            if t.kind == "protocol":
                protocols.add(t.name)
    for f in swift_files:
        for t in f.types:
            if t.kind != "protocol":
                for base in t.inherits:
                    if base in protocols and base not in protocol_impls:
                        protocol_impls[base] = t.name

    type_module: dict[str, str] = {}
    for f in swift_files:
        for t in f.types:
            type_module.setdefault(t.name, f.module)

    def add_fn(owner: str, module: str, fdecl: FuncDecl, file_ir: SwiftFileIR) -> None:
        base_name = fdecl.name.split("(", 1)[0]
        if base_name in SWIFT_LOGISTIC_FUNCS or base_name.startswith("_"):
            return
        sig, body, src = _extract_swift_body(file_ir.raw_lines, fdecl.line, fdecl.end_line)
        if not body:
            return
        fid = f"{owner}.{base_name}" if owner else f"{file_ir.module}.{base_name}"
        if fid in entries:
            fid = f"{fid}:{fdecl.line}"
        route = _detect_swift_http_route(src)
        entry = FnEntry(
            id=fid,
            lang="swift",
            module=module,
            owner=owner or file_ir.module,
            name=base_name,
            file_path=file_ir.path,
            line=fdecl.line,
            end_line=fdecl.end_line,
            is_async=fdecl.has_async,
            is_throws=fdecl.has_throws,
            signature=sig,
            source=src,
            body_lines=body,
            http_route=route,
        )
        entries[fid] = entry
        by_short[base_name].append(fid)

    for f in swift_files:
        for t in f.types:
            if t.kind == "protocol":
                continue
            for m in t.methods:
                add_fn(t.name, f.module, m, f)
        for ext in f.extensions:
            owner = ext.target_name
            mod = type_module.get(owner, f.module)
            for m in ext.methods:
                add_fn(owner, mod, m, f)
        for fn in f.free_funcs:
            add_fn("", f.module, fn, f)

    return entries, by_short, protocol_impls


def _collect_python_functions(
    root: Path,
    server_dir: str,
) -> tuple[dict[str, FnEntry], dict[str, list[str]], dict[tuple[str, str], str]]:
    entries: dict[str, FnEntry] = {}
    by_short: dict[str, list[str]] = defaultdict(list)
    http_handlers: dict[tuple[str, str], str] = {}

    server = root / server_dir
    if not server.exists():
        return entries, by_short, http_handlers

    py_paths: list[Path] = []
    for name in ("service.py", "jobs.py", "importer.py", "narration.py", "sources.py", "package.py", "markdown.py", "publisher.py"):
        p = server / name
        if p.exists():
            py_paths.append(p)
    for sub in ("adapters", "net"):
        folder = server / sub
        if folder.exists():
            py_paths.extend(sorted(p for p in folder.glob("*.py") if p.name != "__init__.py"))

    for path in py_paths:
        rel = path.relative_to(root).as_posix()
        sub_rel = path.relative_to(server)
        mod = f"py:{sub_rel.parts[0]}" if len(sub_rel.parts) > 1 else f"py:{path.stem}"
        raw = path.read_text(encoding="utf-8")
        raw_lines = raw.splitlines()
        tree = ast.parse(raw, filename=str(path))

        def register(node: ast.FunctionDef | ast.AsyncFunctionDef, owner: str) -> None:
            if node.name.startswith("__") and node.name.endswith("__"):
                return
            fid = f"{mod}.{owner}.{node.name}" if owner else f"{mod}.{node.name}"
            end_line = node.end_lineno or node.lineno
            src_lines = raw_lines[node.lineno - 1 : end_line]
            route: tuple[str, str] | None = None
            for dec in node.decorator_list:
                if (
                    isinstance(dec, ast.Call)
                    and isinstance(dec.func, ast.Attribute)
                    and dec.func.attr in ("get", "post", "put", "delete", "patch")
                    and dec.args
                    and isinstance(dec.args[0], ast.Constant)
                    and isinstance(dec.args[0].value, str)
                ):
                    route = (dec.func.attr.upper(), _normalize_http_path(dec.args[0].value))
                    http_handlers[route] = fid
            entry = FnEntry(
                id=fid,
                lang="python",
                module=mod,
                owner=owner or mod.removeprefix("py:"),
                name=node.name,
                file_path=rel,
                line=node.lineno,
                end_line=end_line,
                is_async=isinstance(node, ast.AsyncFunctionDef),
                is_throws=True,
                signature=src_lines[0].strip() if src_lines else node.name,
                source="\n".join(src_lines),
                body_lines=src_lines[1:],
                http_route=route,
                py_node=node,
            )
            entries[fid] = entry
            by_short[node.name].append(fid)

        for node in tree.body:
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                register(node, "")
            elif isinstance(node, ast.ClassDef):
                for item in node.body:
                    if isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef)):
                        register(item, node.name)

    return entries, by_short, http_handlers


def _resolve_swift_call(
    recv: str | None,
    name: str,
    caller: FnEntry,
    entries: dict[str, FnEntry],
    by_short: dict[str, list[str]],
    protocol_impls: dict[str, str],
) -> str | None:
    if name in SWIFT_NOISE_CALLS or name in SWIFT_LOGISTIC_FUNCS:
        return None
    if recv:
        if recv in ("self", "Self"):
            same = f"{caller.owner}.{name}"
            if same in entries:
                return same
            impl = protocol_impls.get(caller.owner)
            if impl and f"{impl}.{name}" in entries:
                return f"{impl}.{name}"
        if f"{recv}.{name}" in entries:
            return f"{recv}.{name}"
        impl = protocol_impls.get(recv)
        if impl and f"{impl}.{name}" in entries:
            return f"{impl}.{name}"
        recv_low = recv.lower()
        for cid in by_short.get(name, []):
            c = entries[cid]
            if c.lang != "swift":
                continue
            owner_low = c.owner.lower()
            if recv_low == owner_low or owner_low.endswith(recv_low) or recv_low.endswith(owner_low):
                return cid
        if recv == "port":
            if f"ServerClient.{name}" in entries:
                return f"ServerClient.{name}"
            if f"ServerPort.{name}" in entries:
                return f"ServerPort.{name}"
    else:
        same = f"{caller.owner}.{name}"
        if same in entries:
            return same
        impl = protocol_impls.get(caller.owner)
        if impl and f"{impl}.{name}" in entries:
            return f"{impl}.{name}"

    swift_hits = [cid for cid in by_short.get(name, []) if entries[cid].lang == "swift"]
    if len(swift_hits) == 1:
        return swift_hits[0]
    same_mod = [cid for cid in swift_hits if entries[cid].module == caller.module]
    if len(same_mod) == 1:
        return same_mod[0]
    return None


def _detect_swift_io(line: str) -> tuple[str, str] | None:
    for tag, label, pat in SWIFT_IO_PATTERNS:
        if pat.search(line):
            return tag, label
    return None


def _collect_braced_block(lines: list[str], start: int) -> tuple[list[str], int]:
    """Collect lines inside `{ ... }` starting at `start` (which contains opening `{`).

    If the closing `}` shares a line with `} catch` or `} else`, returns `next_i = i`
    (pointing to that chained clause line) so callers can parse the continuation.
    """
    depth = 0
    body: list[str] = []
    i = start
    while i < len(lines):
        line = lines[i]
        clean = _strip_comments_and_strings(line)
        if i == start:
            # Skip any leading `}` from a chained `} catch {` or `} else {` header
            pos = clean.find("{")
            if pos < 0:
                return [], i + 1
            for ch in clean[pos:]:
                if ch == "{":
                    depth += 1
                elif ch == "}":
                    depth -= 1
                    if depth <= 0:
                        return [], i + 1
        else:
            closed_here = False
            rest_after_close = ""
            for idx, ch in enumerate(clean):
                if ch == "{":
                    depth += 1
                elif ch == "}":
                    depth -= 1
                    if depth <= 0:
                        closed_here = True
                        rest_after_close = clean[idx + 1 :].strip()
                        break
            if closed_here:
                if rest_after_close.startswith(("catch", "else")):
                    return body, i
                return body, i + 1
            body.append(line)
        i += 1
    return body, i


def _parse_swift_flow(
    fn: FnEntry,
    entries: dict[str, FnEntry],
    by_short: dict[str, list[str]],
    protocol_impls: dict[str, str],
    http_handlers: dict[tuple[str, str], str],
) -> dict[str, Any]:
    nodes: list[dict[str, Any]] = []
    edges: list[dict[str, Any]] = []
    counter = 0

    def add_node(
        kind: str,
        label: str,
        *,
        target: str | None = None,
        io_tag: str | None = None,
        is_async: bool = False,
        snippet: str = "",
    ) -> str:
        nonlocal counter
        counter += 1
        nid = f"n{counter}"
        node: dict[str, Any] = {
            "id": nid,
            "kind": kind,
            "label": _short(label, 42),
        }
        if target and target != fn.id:
            node["target"] = target
        if io_tag:
            node["io"] = io_tag
        if is_async:
            node["async"] = True
        if snippet.strip():
            node["snippet"] = snippet.strip()
        nodes.append(node)
        return nid

    def link(fr: str | None, to: str, *, label: str = "", kind: str = "flow") -> None:
        if not fr or fr == to:
            return
        edges.append({"from": fr, "to": to, "label": _short(label, 22) if label else "", "kind": kind})

    def link_all(tails: list[tuple[str, str, str]], to: str) -> None:
        for tail_id, edge_label, edge_kind in tails:
            link(tail_id, to, label=edge_label, kind=edge_kind)

    # If this Swift method makes an HTTP call, emit the HTTP boundary block directly wired to Python!
    if fn.http_route is not None:
        method, path = fn.http_route
        py_target = http_handlers.get((method, path))
        http_id = add_node(
            "io",
            f"{method} {path}",
            target=py_target,
            io_tag="NET",
            is_async=fn.is_async,
            snippet=fn.source,
        )
        return {"nodes": nodes, "edges": edges, "roots": [http_id]}

    def parse_lines(lines: list[str], incoming: list[tuple[str, str, str]]) -> list[tuple[str, str, str]]:
        tails = list(incoming)
        i = 0
        while i < len(lines):
            raw = lines[i]
            s = raw.strip()
            if not s or s.startswith("//") or s in ("}", "break", "continue", "default:"):
                i += 1
                continue

            # switch <expr> { ... }
            if s.startswith("switch ") and "{" in _strip_comments_and_strings(raw):
                expr = s[len("switch ") :].split("{", 1)[0].strip()
                block, next_i = _collect_braced_block(lines, i)
                br_id = add_node("branch", f"switch {expr}", snippet="\n".join([raw] + block[:18]))
                link_all(tails, br_id)
                out_tails: list[tuple[str, str, str]] = []
                cases: list[tuple[str, list[str]]] = []
                cur_label: str | None = None
                cur_body: list[str] = []
                inner_depth = 0
                for bl in block:
                    bs = bl.strip()
                    if inner_depth == 0 and (bs.startswith("case ") or bs.startswith("default:")):
                        if cur_label is not None:
                            cases.append((cur_label, cur_body))
                        cur_label = bs.removeprefix("case ").removeprefix("let ").rstrip(":").strip()
                        cur_body = []
                    else:
                        cur_body.append(bl)
                    inner_depth += _brace_delta(bl)
                if cur_label is not None:
                    cases.append((cur_label, cur_body))
                for clabel, cbody in cases:
                    if clabel == "default" and all(x.strip() in ("", "break", "return") for x in cbody):
                        continue
                    short_case = _short(clabel.replace("let ", ""), 20)
                    sub_tails = parse_lines(cbody, [(br_id, short_case, "branch")])
                    if sub_tails and sub_tails != [(br_id, short_case, "branch")]:
                        out_tails.extend(sub_tails)
                tails = out_tails if out_tails else [(br_id, "", "flow")]
                i = next_i
                continue

            # while / for loop
            if (s.startswith("while ") or s.startswith("for ")) and "{" in _strip_comments_and_strings(raw):
                hdr = s.split("{", 1)[0].strip()
                block, next_i = _collect_braced_block(lines, i)
                loop_id = add_node("loop", hdr, snippet="\n".join([raw] + block[:16]))
                link_all(tails, loop_id)
                body_tails = parse_lines(block, [(loop_id, "loop", "flow")])
                for tid, _, _ in body_tails:
                    if tid != loop_id:
                        link(tid, loop_id, label="↻", kind="loop")
                tails = [(loop_id, "done", "flow")]
                i = next_i
                continue

            # do { ... } catch { ... }
            if s.startswith("do ") or s == "do {":
                block, next_i = _collect_braced_block(lines, i)
                before_do_n = len(nodes)
                happy_tails = parse_lines(block, tails)
                # Anchor catch to the first async/throwing call inside do (so happy & error fork cleanly in parallel)
                do_nodes = nodes[before_do_n:]
                throw_anchor = next(
                    (n["id"] for n in do_nodes if n.get("async") or n["kind"] in ("call", "branch")),
                    happy_tails[0][0] if happy_tails else (tails[0][0] if tails else None),
                )
                err_tails: list[tuple[str, str, str]] = []
                check_i = next_i
                while check_i < len(lines):
                    cs = lines[check_i].strip()
                    if re.match(r"^\}?\s*catch\b", cs) and "{" in _strip_comments_and_strings(lines[check_i]):
                        cond = cs.split("catch", 1)[1].split("{", 1)[0].strip()
                        cblock, after_c = _collect_braced_block(lines, check_i)
                        if not all(x.strip() in ("", "return", "break") for x in cblock):
                            err_label = f"catch {cond}" if cond else "catch error"
                            cid = add_node("branch", err_label, snippet="\n".join([lines[check_i]] + cblock[:12]))
                            link(throw_anchor, cid, label="err", kind="error")
                            ctails = parse_lines(cblock, [(cid, "", "error")])
                            err_tails.extend(ctails)
                        check_i = after_c
                        next_i = after_c
                    else:
                        break
                tails = happy_tails + err_tails
                i = next_i
                continue

            # guard ... else { ... }
            if s.startswith("guard "):
                block, next_i = _collect_braced_block(lines, i)
                joined_else = " ".join(x.strip() for x in block)
                if "throw " in joined_else:
                    cond = s[len("guard ") :].split(" else", 1)[0].strip()
                    gid = add_node("branch", f"guard {cond}", snippet="\n".join([raw] + block))
                    link_all(tails, gid)
                    err_txt = joined_else.split("throw ", 1)[1].strip()
                    eid = add_node("io", f"throw {err_txt}", io_tag="ERR", snippet=joined_else)
                    link(gid, eid, label="else", kind="error")
                    tails = [(gid, "ok", "flow")]
                else:
                    # Pure logistic guard (e.g. `guard let x = ... else { return }`): keep any call inside condition!
                    tails = _emit_line_ops(raw, tails, lines, i)
                i = next_i
                continue

            # if ... { ... }
            if s.startswith("if ") and "{" in _strip_comments_and_strings(raw):
                cond = s[len("if ") :].split("{", 1)[0].strip()
                block, next_i = _collect_braced_block(lines, i)
                # Peek if block has any actual ops before creating a branch node
                preview_nodes_before = len(nodes)
                preview_edges_before = len(edges)
                bid = add_node("branch", f"if {cond}", snippet="\n".join([raw] + block[:14]))
                sub_tails = parse_lines(block, [(bid, "yes", "branch")])
                if len(nodes) == preview_nodes_before + 1:
                    # Empty logistic if — drop the empty branch box
                    nodes.pop()
                    del edges[preview_edges_before:]
                else:
                    link_all(tails, bid)
                    # Check if there is an else block right at next_i
                    else_tails: list[tuple[str, str, str]] = [(bid, "no", "branch")]
                    if next_i < len(lines) and re.match(r"^\}?\s*else\b", lines[next_i].strip()):
                        eblock, after_e = _collect_braced_block(lines, next_i)
                        et = parse_lines(eblock, [(bid, "no", "branch")])
                        if et != [(bid, "no", "branch")]:
                            else_tails = et
                        next_i = after_e
                    tails = sub_tails + else_tails
                i = next_i
                continue

            # Single statement / multi-line call expression
            stmt_lines = [raw]
            paren_bal = _strip_comments_and_strings(raw).count("(") - _strip_comments_and_strings(raw).count(")")
            j = i + 1
            while paren_bal > 0 and j < len(lines):
                stmt_lines.append(lines[j])
                clean_j = _strip_comments_and_strings(lines[j])
                paren_bal += clean_j.count("(") - clean_j.count(")")
                j += 1
            joined = " ".join(x.strip() for x in stmt_lines)
            tails = _emit_line_ops(joined, tails, stmt_lines, 0)
            i = j

        return tails

    def _emit_line_ops(
        stmt: str,
        tails: list[tuple[str, str, str]],
        stmt_lines: list[str],
        _unused: int,
    ) -> list[tuple[str, str, str]]:
        snippet = "\n".join(stmt_lines)
        is_async = "await " in stmt

        # 1. Explicit state transition (`state = .next` or `job.phase = .failed(...)`)
        sm = SWIFT_STATE_ASSIGN_RE.search(stmt)
        if sm and "==" not in stmt:
            rhs = sm.group(1).strip()
            nid = add_node("compute", f"→ {rhs}", snippet=snippet)
            link_all(tails, nid)
            return [(nid, "", "flow")]

        # 2. Event dispatch (`send(.finished)`, `onStep(...)`)
        send_m = SWIFT_SEND_RE.search(stmt)
        if send_m:
            arg = send_m.group(1).strip()
            fn_name = "send" if "send(" in stmt else "onStep"
            nid = add_node("io", f"{fn_name}({arg})", io_tag="UI", snippet=snippet)
            link_all(tails, nid)
            return [(nid, "", "flow")]

        # 3. Project calls in this statement
        resolved_calls: list[tuple[str, str]] = []
        seen_targets: set[str] = set()
        for m in SWIFT_CALL_RE.finditer(_strip_comments_and_strings(stmt)):
            recv = m.group("recv")
            name = m.group("name")
            target = _resolve_swift_call(recv, name, fn, entries, by_short, protocol_impls)
            if target and target != fn.id and target not in seen_targets:
                seen_targets.add(target)
                callee = entries[target]
                label = f"{callee.owner}.{callee.name}()" if callee.owner != fn.owner else f"{callee.name}()"
                resolved_calls.append((target, label))

        if resolved_calls:
            # Order inner argument calls before outer wrapper call (e.g. pollDelay() -> sleepIfNeeded())
            if len(resolved_calls) == 2 and "(" in stmt and stmt.find(resolved_calls[0][1].rstrip("()")) < stmt.find(resolved_calls[1][1].rstrip("()")):
                outer_name = resolved_calls[0][1].split(".")[-1].rstrip("()")
                inner_name = resolved_calls[1][1].split(".")[-1].rstrip("()")
                if re.search(rf"\b{re.escape(outer_name)}\s*\([^)]*\b{re.escape(inner_name)}\s*\(", stmt):
                    resolved_calls.reverse()
            cur_tails = tails
            for target, label in resolved_calls:
                callee = entries[target]
                call_io = None
                if callee.http_route:
                    call_io = "NET"
                nid = add_node(
                    "call",
                    label,
                    target=target,
                    io_tag=call_io,
                    is_async=is_async or callee.is_async,
                    snippet=snippet,
                )
                link_all(cur_tails, nid)
                cur_tails = [(nid, "", "async" if is_async else "flow")]
            return cur_tails

        # 4. Direct OS I/O call (Disk, HTTP, SQLite, AV, Sleep, ...)
        io_hit = _detect_swift_io(stmt)
        if io_hit:
            tag, label = io_hit
            call_m = SWIFT_CALL_RE.search(_strip_comments_and_strings(stmt))
            op_name = f"{call_m.group('name')}()" if call_m else label
            nid = add_node("io", op_name, io_tag=tag, is_async=is_async, snippet=snippet)
            link_all(tails, nid)
            return [(nid, "", "async" if is_async else "flow")]

        # 5. Explicit throw
        if stmt.strip().startswith("throw "):
            err_txt = stmt.strip()[len("throw ") :]
            nid = add_node("io", f"throw {err_txt}", io_tag="ERR", snippet=snippet)
            link_all(tails, nid)
            return []

        # Otherwise: pure logistic binding / alias / wiring -> HIDDEN!
        return tails

    parse_lines(fn.body_lines, [])

    # If a pure leaf function (Algorithm / Selector / Math) had zero calls/branches/IO,
    # keep ONE clean compute block representing the actual math/transform!
    if not nodes:
        meaningful = [l.strip() for l in fn.body_lines if l.strip() and not l.strip().startswith("//")]
        if meaningful:
            summary = meaningful[-1]
            add_node("compute", summary, snippet=fn.source)

    return {"nodes": nodes, "edges": edges}


def _resolve_python_call(
    call: ast.Call,
    caller: FnEntry,
    entries: dict[str, FnEntry],
    by_short: dict[str, list[str]],
) -> str | None:
    fn = call.func
    if isinstance(fn, ast.Attribute):
        name = fn.attr
        recv = fn.value.id if isinstance(fn.value, ast.Name) else None
    elif isinstance(fn, ast.Name):
        name = fn.id
        recv = None
    else:
        return None
    if name in PYTHON_NOISE_CALLS:
        return None
    if recv:
        direct = f"py:{recv}.{name}"
        if direct in entries:
            return direct
    same_mod = f"{caller.module}.{name}"
    if same_mod in entries:
        return same_mod
    py_hits = [cid for cid in by_short.get(name, []) if entries[cid].lang == "python"]
    if len(py_hits) == 1:
        return py_hits[0]
    return None


def _parse_python_flow(
    fn: FnEntry,
    entries: dict[str, FnEntry],
    by_short: dict[str, list[str]],
) -> dict[str, Any]:
    nodes: list[dict[str, Any]] = []
    edges: list[dict[str, Any]] = []
    counter = 0

    def add_node(
        kind: str,
        label: str,
        *,
        target: str | None = None,
        io_tag: str | None = None,
        is_async: bool = False,
        snippet: str = "",
    ) -> str:
        nonlocal counter
        counter += 1
        nid = f"p{counter}"
        node: dict[str, Any] = {"id": nid, "kind": kind, "label": _short(label, 42)}
        if target and target != fn.id:
            node["target"] = target
        if io_tag:
            node["io"] = io_tag
        if is_async:
            node["async"] = True
        if snippet.strip():
            node["snippet"] = snippet.strip()
        nodes.append(node)
        return nid

    def link(fr: str | None, to: str, *, label: str = "", kind: str = "flow") -> None:
        if not fr or fr == to:
            return
        edges.append({"from": fr, "to": to, "label": _short(label, 22) if label else "", "kind": kind})

    def link_all(tails: list[tuple[str, str, str]], to: str) -> None:
        for tid, elab, ekind in tails:
            link(tid, to, label=elab, kind=ekind)

    py_node = fn.py_node
    if py_node is None:
        return {"nodes": [], "edges": []}

    def walk_stmts(stmts: list[ast.stmt], incoming: list[tuple[str, str, str]]) -> list[tuple[str, str, str]]:
        tails = list(incoming)
        for stmt in stmts:
            if isinstance(stmt, (ast.With, ast.AsyncWith)):
                tails = walk_stmts(stmt.body, tails)
                continue
            if isinstance(stmt, ast.Try):
                happy = walk_stmts(stmt.body, tails)
                err_tails: list[tuple[str, str, str]] = []
                for h in stmt.handlers:
                    htype = ast.unparse(h.type) if h.type else "error"
                    cid = add_node("branch", f"except {htype}", snippet=ast.unparse(h))
                    anchor = happy[0][0] if happy else (tails[0][0] if tails else None)
                    link(anchor, cid, label="err", kind="error")
                    err_tails.extend(walk_stmts(h.body, [(cid, "", "error")]))
                tails = happy + err_tails
                continue
            if isinstance(stmt, ast.If):
                test_src = ast.unparse(stmt.test)
                bid = add_node("branch", f"if {test_src}", snippet=ast.unparse(stmt))
                before = len(nodes)
                edges_before = len(edges)
                then_t = walk_stmts(stmt.body, [(bid, "yes", "branch")])
                else_t = walk_stmts(stmt.orelse, [(bid, "no", "branch")]) if stmt.orelse else [(bid, "no", "branch")]
                if len(nodes) == before:
                    nodes.pop()
                    del edges[edges_before:]
                else:
                    link_all(tails, bid)
                    tails = then_t + else_t
                continue
            if isinstance(stmt, (ast.For, ast.AsyncFor, ast.While)):
                hdr = f"while {ast.unparse(stmt.test)}" if isinstance(stmt, ast.While) else f"for {ast.unparse(stmt.target)} in {ast.unparse(stmt.iter)}"
                lid = add_node("loop", hdr, snippet=ast.unparse(stmt))
                link_all(tails, lid)
                bt = walk_stmts(stmt.body, [(lid, "loop", "flow")])
                for tid, _, _ in bt:
                    if tid != lid:
                        link(tid, lid, label="↻", kind="loop")
                tails = [(lid, "done", "flow")]
                continue
            if isinstance(stmt, ast.Raise):
                txt = ast.unparse(stmt)
                eid = add_node("io", txt, io_tag="ERR", snippet=txt)
                link_all(tails, eid)
                tails = []
                continue

            src = ast.unparse(stmt)
            calls: list[tuple[str, str]] = []
            seen: set[str] = set()

            def _collect_calls_postorder(node: ast.AST) -> None:
                for child in ast.iter_child_nodes(node):
                    _collect_calls_postorder(child)
                if isinstance(node, ast.Call):
                    target = _resolve_python_call(node, fn, entries, by_short)
                    if target and target != fn.id and target not in seen:
                        seen.add(target)
                        callee = entries[target]
                        mod_short = callee.module.removeprefix("py:")
                        label = f"{mod_short}.{callee.name}()" if callee.module != fn.module else f"{callee.name}()"
                        calls.append((target, label))

            _collect_calls_postorder(stmt)
            if calls:
                for target, label in calls:
                    nid = add_node("call", label, target=target, snippet=src)
                    link_all(tails, nid)
                    tails = [(nid, "", "flow")]
            else:
                for tag, io_label, pat in PYTHON_IO_PATTERNS:
                    if pat.search(src):
                        nid = add_node("io", _short(src, 36), io_tag=tag, snippet=src)
                        link_all(tails, nid)
                        tails = [(nid, "", "flow")]
                        break
        return tails

    walk_stmts(py_node.body, [])
    if not nodes:
        summary = fn.body_lines[-1].strip() if fn.body_lines else fn.name
        add_node("compute", summary, snippet=fn.source)
    return {"nodes": nodes, "edges": edges}


def build_diagram_model(root: Path, manifest: dict) -> dict[str, Any]:
    swift_paths = discover_swift_files(root, manifest["swift_roots"])
    swift_ir = parse_swift_files(root, swift_paths)
    python_ir = parse_python_server(root, manifest["python_root"])
    audit = run_audit(swift_ir, python_ir, manifest)

    swift_fns, swift_by_short, protocol_impls = _collect_swift_functions(swift_ir)
    py_fns, py_by_short, http_handlers = _collect_python_functions(root, manifest["python_root"])

    all_entries: dict[str, FnEntry] = {**swift_fns, **py_fns}

    flows: dict[str, dict[str, Any]] = {}
    for fid, entry in all_entries.items():
        if entry.lang == "swift":
            graph = _parse_swift_flow(entry, swift_fns, swift_by_short, protocol_impls, http_handlers)
        else:
            graph = _parse_python_flow(entry, py_fns, py_by_short)
        flows[fid] = {
            "id": fid,
            "lang": entry.lang,
            "module": entry.module,
            "owner": entry.owner,
            "name": entry.name,
            "file": entry.file_path,
            "line": entry.line,
            "async": entry.is_async,
            "http": f"{entry.http_route[0]} {entry.http_route[1]}" if entry.http_route else None,
            "nodes": graph["nodes"],
            "edges": graph["edges"],
        }

    # Annotate expandable inner counts on every call/io node with a target
    for flow in flows.values():
        for node in flow["nodes"]:
            target = node.get("target")
            if target and target in flows:
                inner_n = len(flows[target]["nodes"])
                if inner_n > 0:
                    node["expandable"] = True
                    node["inner_count"] = inner_n

    # Build System overview graph (Swift modules + Python server modules + HTTP wire)
    layers: dict[str, int] = manifest.get("layers", {})
    sys_nodes: list[dict[str, Any]] = []
    sys_edges: list[dict[str, Any]] = []

    module_fn_counts: dict[str, int] = defaultdict(int)
    module_entries: dict[str, list[str]] = defaultdict(list)
    for fid, f in flows.items():
        module_fn_counts[f["module"]] += 1
        if len(f["nodes"]) >= 2:
            module_entries[f["module"]].append(fid)

    swift_mods = sorted({f.module for f in swift_ir})
    layer_names = {
        4: "Shell",
        3: "Features",
        2: "Domain & Stores",
        1: "Engines",
        0: "Foundations",
    }
    used_layers: set[int] = set()
    for mod in swift_mods:
        lnum = layers.get(mod, 2)
        used_layers.add(lnum)
        sys_nodes.append(
            {
                "id": f"mod:{mod}",
                "kind": "module",
                "parent": f"layer:{lnum}",
                "label": mod,
                "module": mod,
                "layer": lnum,
                "fn_count": module_fn_counts.get(mod, 0),
                "entries": sorted(module_entries.get(mod, []), key=lambda x: -len(flows[x]["nodes"]))[:12],
            }
        )
    for lnum in sorted(used_layers, reverse=True):
        sys_nodes.append(
            {
                "id": f"layer:{lnum}",
                "kind": "cluster",
                "label": layer_names.get(lnum, f"Layer {lnum}"),
            }
        )

    py_mods = sorted({f"py:{p.module}" for p in python_ir})
    if py_mods:
        sys_nodes.append({"id": "layer:server", "kind": "cluster", "label": "Python Server"})
        for pmod in py_mods:
            sys_nodes.append(
                {
                    "id": f"mod:{pmod}",
                    "kind": "module",
                    "parent": "layer:server",
                    "label": pmod.removeprefix("py:"),
                    "module": pmod,
                    "layer": -1,
                    "fn_count": module_fn_counts.get(pmod, 0),
                    "entries": sorted(module_entries.get(pmod, []), key=lambda x: -len(flows[x]["nodes"]))[:12],
                }
            )

    valid_sys_ids = {n["id"] for n in sys_nodes if n["kind"] == "module"}
    for e in audit.swift_edges:
        fr, to = f"mod:{e.source}", f"mod:{e.target}"
        if fr in valid_sys_ids and to in valid_sys_ids:
            sys_edges.append(
                {
                    "from": fr,
                    "to": to,
                    "kind": "error" if (e.is_cycle or e.is_upward) else "flow",
                    "label": "",
                    "symbols": e.symbols[:6],
                }
            )
    for e in audit.python_edges:
        fr, to = f"mod:py:{e.source}", f"mod:py:{e.target}"
        if fr in valid_sys_ids and to in valid_sys_ids:
            sys_edges.append(
                {
                    "from": fr,
                    "to": to,
                    "kind": "error" if (e.is_cycle or e.is_upward) else "flow",
                    "label": "",
                    "symbols": e.symbols[:6],
                }
            )
    if "Server" in swift_mods and "py:service" in py_mods:
        sys_edges.append(
            {
                "from": "mod:Server",
                "to": "mod:py:service",
                "kind": "http",
                "label": f"HTTP ({len(http_handlers)})",
                "symbols": [f"{m} {p}" for (m, p) in sorted(http_handlers)],
            }
        )

    # Pick high-signal entry flows (multi-step orchestrators, reducers, server routes)
    ranked = sorted(
        (f for f in flows.values() if len(f["nodes"]) >= 2),
        key=lambda f: (
            0 if f["id"] in {
                "ImportJobs.run",
                "LibrarySync.run",
                "ServerPort.finished",
                "ImportJob.reduce",
                "SyncState.reduce",
                "ImportJobs.reattachActiveJobs",
                "py:service.start_job",
                "py:jobs.submit",
            } else 1,
            -len(f["nodes"]),
            f["id"],
        ),
    )

    return {
        "stats": {
            "files": audit.file_count,
            "functions": len(flows),
            "http_routes": len(http_handlers),
            "violations": sum(1 for v in audit.violations if v.severity == "error"),
        },
        "system": {"nodes": sys_nodes, "edges": sys_edges},
        "featured": [f["id"] for f in ranked[:24]],
        "flows": flows,
    }


def write_diagram(root: Path, manifest: dict, out_dir: Path) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    model = build_diagram_model(root, manifest)
    (out_dir / "code_model.json").write_text(
        json.dumps(model, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )

    has_local_elk = False
    for candidate in ELK_LOCAL_CANDIDATES:
        if candidate.exists():
            shutil.copy2(candidate, out_dir / "elk.bundled.js")
            has_local_elk = True
            break

    html_path = out_dir / "diagram.html"
    html_path.write_text(render_diagram_html(model, local_elk=has_local_elk), encoding="utf-8")
    return html_path


def main() -> int:
    manifest = json.loads((ARCH_DIR / "manifest.json").read_text(encoding="utf-8"))
    out_dir = Path.home() / "Library" / "Application Support" / "REED" / "arch"
    html_path = write_diagram(ROOT, manifest, out_dir)
    print(f"Block diagram written to: {html_path}")
    if "--open" in sys.argv:
        subprocess.run(["open", str(html_path)], check=False)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
