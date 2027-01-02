#!/usr/bin/env python3
from __future__ import annotations

import ast
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from swift_ast import classify_type_role, parse_swift_files
from wire_render import render_html

ARCH_DIR = Path(__file__).resolve().parent
ROOT = ARCH_DIR.parent
DEFAULT_OUT = Path.home() / "Library" / "Application Support" / "REED" / "arch" / "wire_proto.html"

SWIFT_FILES: list[Path] = [
    ROOT / "App" / "REED" / "Import" / "ImportJobs.swift",
    ROOT / "App" / "REED" / "Import" / "ImportTransitions.swift",
    ROOT / "App" / "REED" / "Import" / "ImportActivity.swift",
    ROOT / "App" / "REED" / "Server" / "ServerClient.swift",
    ROOT / "App" / "REED" / "Server" / "PollSchedule.swift",
    ROOT / "App" / "REED" / "Server" / "ServerConnection.swift",
    ROOT / "App" / "REED" / "Video" / "VideoReaderView.swift",
]

PYTHON_FILES: list[tuple[str, Path]] = [
    ("service", ROOT / "server" / "service.py"),
    ("jobs", ROOT / "server" / "jobs.py"),
]

RANGE_RE = re.compile(r"range=\[[^:\]]+:(\d+):\d+\s*-\s*line:(\d+):\d+\]")
LINE_START_RE = re.compile(r"range=\[[^:\]]+:(\d+):\d+")
HTTP_PATH_RE = re.compile(r'authorizedRequest\s*\(\s*path:\s*"([^"]+)"')
HTTP_METHOD_RE = re.compile(r'\.httpMethod\s*=\s*"([A-Z]+)"')

TYPE_COLORS: dict[str, str] = {
    "Bool": "#111827",
    "Duration": "#d97706",
    "ContinuousClock.Instant": "#7c3aed",
    "Int": "#2563eb",
    "Double": "#2563eb",
    "ServerJob": "#0d9488",
    "ImportJob": "#0d9488",
    "ImportJob.Phase": "#0284c7",
    "ImportJob.Place": "#14b8a6",
    "ImportJob.Input": "#6366f1",
    "ImportAction": "#4f46e5",
    "ImportStep": "#0891b2",
    "ServerConnection": "#0284c7",
    "PollSchedule": "#4f46e5",
    "URL": "#ea580c",
    "URLRequest": "#ea580c",
    "UUID": "#7c3aed",
    "String": "#64748b",
    "Error": "#dc2626",
    "ServerError": "#dc2626",
    "UserFacingIssue": "#dc2626",
    "Job": "#0d9488",
    "Delivery": "#0891b2",
    "Void": "#64748b",
    "Unknown": "#64748b",
}

BINARY_PRECEDENCE: dict[str, int] = {
    "*": 30,
    "/": 30,
    "%": 30,
    "+": 20,
    "-": 20,
    "??": 15,
    ">=": 10,
    "<=": 10,
    ">": 10,
    "<": 10,
    "==": 10,
    "!=": 10,
    "&&": 5,
    "||": 4,
}


def _norm_http_path(raw: str) -> str:
    p = raw.strip()
    if not p.startswith("/"):
        p = "/" + p
    p = p.split("?", 1)[0]
    p = re.sub(r"\\?\([^)]+\)", "{id}", p)
    p = re.sub(r"\{[^}]+\}", "{id}", p)
    return p.rstrip("/") or "/"


@dataclass
class SExpr:
    tag: str
    attrs: dict[str, str] = field(default_factory=dict)
    tokens: list[str] = field(default_factory=list)
    children: list[SExpr] = field(default_factory=list)
    line_start: int = 0
    line_end: int = 0

    def child(self, tag: str) -> SExpr | None:
        for item in self.children:
            if item.tag == tag:
                return item
        return None

    def children_of(self, tag: str) -> list[SExpr]:
        return [item for item in self.children if item.tag == tag]

    def line_range(self) -> tuple[int, int]:
        if self.line_start:
            return self.line_start, self.line_end or self.line_start
        return 0, 0


def _tokenize_sexpr(text: str) -> list[str]:
    tokens: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch.isspace():
            i += 1
            continue
        if ch in ("(", ")"):
            tokens.append(ch)
            i += 1
            continue
        if ch == '"':
            j = i + 1
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == '"':
                    j += 1
                    break
                j += 1
            tokens.append(text[i:j])
            i = j
            continue
        j = i
        bracket = 0
        while j < n:
            cj = text[j]
            if cj == "[":
                bracket += 1
            elif cj == "]":
                bracket = max(0, bracket - 1)
            elif cj == '"':
                j += 1
                while j < n:
                    if text[j] == "\\":
                        j += 2
                        continue
                    if text[j] == '"':
                        break
                    j += 1
            elif bracket == 0 and (cj.isspace() or cj in ("(", ")")):
                break
            j += 1
        tokens.append(text[i:j])
        i = j
    return tokens


def _parse_sexpr(tokens: list[str]) -> SExpr:
    pos = 0
    total = len(tokens)

    def consume(target: SExpr) -> None:
        nonlocal pos
        while pos < total and tokens[pos] != ")":
            tok = tokens[pos]
            if tok == "(":
                target.children.append(read_node())
            elif tok.startswith("range=["):
                m = RANGE_RE.search(tok)
                if m:
                    target.line_start = int(m.group(1))
                    target.line_end = int(m.group(2))
                else:
                    ms = LINE_START_RE.search(tok)
                    if ms:
                        target.line_start = int(ms.group(1))
                        target.line_end = target.line_start
                pos += 1
            elif "=" in tok and not tok.startswith('"'):
                k, v = tok.split("=", 1)
                target.attrs[k] = v[1:-1] if (v.startswith('"') and v.endswith('"')) else v
                pos += 1
            else:
                target.tokens.append(tok[1:-1] if (tok.startswith('"') and tok.endswith('"')) else tok)
                pos += 1

    def read_node() -> SExpr:
        nonlocal pos
        if pos >= total or tokens[pos] != "(":
            return SExpr(tag="__empty__")
        pos += 1
        if pos >= total:
            return SExpr(tag="__empty__")
        head = tokens[pos]
        pos += 1
        if head.startswith("<") and pos < total and tokens[pos] not in (")", "("):
            node = SExpr(tag=head + " " + tokens[pos])
            pos += 1
            consume(node)
        elif "=" in head and not head.startswith('"'):
            key, val = head.split("=", 1)
            if val.startswith('"') and val.endswith('"'):
                node = SExpr(tag=key, tokens=[val[1:-1]])
            else:
                inner = SExpr(tag=val)
                consume(inner)
                node = SExpr(tag=key, children=[inner], line_start=inner.line_start, line_end=inner.line_end)
        else:
            node = SExpr(tag=head)
            consume(node)
        if pos < total and tokens[pos] == ")":
            pos += 1
        return node

    while pos < total and tokens[pos] != "(":
        pos += 1
    return read_node()


def _fix_type_attributed_parens(text: str) -> str:
    lines = text.splitlines()
    for idx, line in enumerate(lines):
        if "(type_attributed" not in line:
            continue
        base_indent = len(line) - len(line.lstrip())
        depth = 0
        for j in range(idx, len(lines)):
            depth += lines[j].count("(") - lines[j].count(")")
            if j > idx:
                nxt_indent = len(lines[j]) - len(lines[j].lstrip())
                if nxt_indent <= base_indent and lines[j].lstrip().startswith("("):
                    if depth == 1:
                        lines[j - 1] = lines[j - 1] + ")"
                    break
    return "\n".join(lines)


def _parse_swift_dump(path: Path) -> SExpr:
    proc = subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-dump-parse", str(path)],
        capture_output=True,
        text=True,
        check=False,
    )
    output = proc.stdout if "(source_file" in proc.stdout else proc.stderr
    if "(source_file" not in output:
        raise RuntimeError(f"swiftc -dump-parse failed for {path}:\n{proc.stderr[:1000]}")
    fixed = _fix_type_attributed_parens(output[output.index("(source_file"):])
    return _parse_sexpr(_tokenize_sexpr(fixed))


def _format_type_node(node: SExpr) -> str:
    if node.tag == "type_unqualified_ident":
        return node.attrs.get("id", "Unknown")
    if node.tag == "type_qualified_ident":
        base = next((c for c in node.children if c.tag.startswith("type_")), None)
        name = node.attrs.get("id", "Unknown")
        return f"{_format_type_node(base)}.{name}" if base else name
    if node.tag == "type_optional" and node.children:
        return _format_type_node(node.children[0])
    if node.tag == "type_array" and node.children:
        return _format_type_node(node.children[0])
    if node.tag == "result" and node.children:
        return _format_type_node(node.children[0])
    return node.attrs.get("id", node.tokens[0] if node.tokens else "Unknown")


def _extract_param_types(raw_lines: list[str], start_line: int, end_line: int) -> dict[str, str]:
    text = "\n".join(raw_lines[start_line - 1 : min(end_line, len(raw_lines))])
    fp = text.find("(")
    if fp < 0:
        return {}
    depth = 0
    ep = -1
    for idx in range(fp, len(text)):
        if text[idx] == "(":
            depth += 1
        elif text[idx] == ")":
            depth -= 1
            if depth == 0:
                ep = idx
                break
    if ep < 0:
        return {}
    parts: list[str] = []
    cur = ""
    pd = 0
    for ch in text[fp + 1 : ep]:
        if ch == "(":
            pd += 1
        elif ch == ")":
            pd -= 1
        elif ch == "," and pd == 0:
            parts.append(cur)
            cur = ""
            continue
        cur += ch
    if cur.strip():
        parts.append(cur)
    out: dict[str, str] = {}
    for p in parts:
        part = p.strip().split("=", 1)[0].strip()
        if ":" not in part:
            continue
        names_part, type_part = part.split(":", 1)
        tname = type_part.strip()
        for prefix in ("inout ", "any ", "@MainActor ", "@escaping "):
            tname = tname.replace(prefix, "")
        tname = tname.strip().rstrip("?").strip("[]")
        if "->" in tname:
            tname = "ImportStep" if "ImportStep" in tname else "Void"
        out[names_part.strip().split()[-1]] = tname
    return out


def _infer_swift_type(expr: dict[str, Any], env: dict[str, str]) -> str:
    k = expr.get("kind")
    if k == "ref":
        return env.get(expr["name"], "Unknown")
    if k == "literal":
        return {"int": "Int", "float": "Double", "bool": "Bool", "string": "String"}.get(expr.get("litKind", ""), "Unknown")
    if k == "member":
        nm = expr["name"]
        if nm in ("zero", "seconds"):
            return "Duration"
        if nm == "now":
            return "ContinuousClock.Instant"
        if nm in ("timedOut", "notAWebLink", "unavailable", "failed"):
            return "Error"
        if nm in ("sending", "resuming", "fetchingCaptions", "saving", "downloadingFromCloud", "readingLibraryFolder"):
            return "ImportStep"
        return "Unknown"
    if k == "field":
        bname = expr["base"].get("name", "")
        if bname == "self":
            return env.get(expr["field"], "Unknown")
        if bname in ("ServerError", "CaptureError"):
            return "Error"
        f = expr["field"]
        if f in ("isQueuedForWork", "isWaiting", "isPreparing", "isStopped", "isCancelled", "isEmpty", "hasSecurityScope"):
            return "Bool"
        if f in ("step", "firstStep", "activeStep"):
            return "ImportStep"
        if f in ("id", "itemID", "serverJobID", "title", "rawURL", "address", "digest", "message", "detail"):
            return "String"
        if f in ("url", "sourceURL", "fileURL", "folderURL", "download"):
            return "URL"
        if f in ("issue", "error"):
            return "Error"
        if f == "jobs":
            return "ImportJob"
        if f == "connection":
            return "ServerConnection"
        return "Unknown"
    if k == "unary":
        return "Bool" if expr["op"] == "!" else _infer_swift_type(expr["arg"], env)
    if k == "binary":
        op = expr["op"]
        lt = _infer_swift_type(expr["left"], env)
        rt = _infer_swift_type(expr["right"], env)
        if op in (">=", "<=", ">", "<", "==", "!=", "&&", "||"):
            return "Bool"
        if op == "+" and "ContinuousClock.Instant" in (lt, rt):
            return "ContinuousClock.Instant"
        if op == "-" and lt == "ContinuousClock.Instant" and rt == "ContinuousClock.Instant":
            return "Duration"
        if op == "??":
            return lt if lt != "Unknown" else rt
        if "Duration" in (lt, rt):
            return "Duration"
        return lt if lt != "Unknown" else rt
    if k == "call":
        cname = expr["callee"].get("name") or expr["callee"].get("field") or ""
        if cname == "PollSchedule":
            return "PollSchedule"
        if cname == "ImportJob":
            return "ImportJob"
        if cname == "UUID":
            return "UUID"
        if cname == "URL":
            return "URL"
        if cname in ("min", "max") and expr["args"]:
            return _infer_swift_type(expr["args"][0]["value"], env)
        if cname in ("seconds", "pollDelay", "reconnectDelay"):
            return "Duration"
        if cname in ("advanced", "contains", "isTransientPollError", "place"):
            return "Bool"
        if cname in ("job", "decoded", "repeatingDrops", "startJob", "startFileJob", "startVideoDownload", "retryCaptions", "finished", "activeJobs"):
            return "ServerJob"
        if cname == "authorizedRequest":
            return "URLRequest"
        if cname in ("delivery", "videoFile", "downloadedFile"):
            return "URL"
        if cname == "configured":
            return "ServerConnection"
        if cname in ("issueFor", "userFacingIssue", "failureIssue", "from"):
            return "UserFacingIssue"
        if cname in ("reconnecting", "reading"):
            return "ImportStep"
        if cname in ("sleepIfNeeded", "sleep", "ensureNotStalled", "recordPoll", "onStep", "send", "forget", "run", "addFile", "transfer", "cancelDeletedCards", "showFirstPreparingJob"):
            return "Void"
        return "Unknown"
    if k in ("try", "await", "opt_try", "force_try", "opt_eval"):
        return _infer_swift_type(expr["arg"], env)
    if k == "closure":
        return _infer_swift_type(expr["body"], env) if expr.get("body") else "Void"
    if k in ("match", "is"):
        return "Bool"
    if k == "ternary":
        return _infer_swift_type(expr["then"], env)
    return "Unknown"


def _is_op(node: SExpr) -> bool:
    return node.tag in ("unresolved_decl_ref_expr", "coalesce_expr") and (
        node.tag == "coalesce_expr" or node.attrs.get("name", "") in BINARY_PRECEDENCE
    )


def _op_name(node: SExpr) -> str:
    return "??" if node.tag == "coalesce_expr" else node.attrs.get("name", "?")


def _build_prec(items: list[SExpr], env: dict[str, str], line: int) -> dict[str, Any]:
    if not items:
        return {"kind": "literal", "litKind": "empty", "value": "", "type": "Void", "line": line}
    if len(items) == 1:
        return _build_swift_expr(items[0], env, line)
    vals: list[dict[str, Any]] = []
    ops: list[str] = []
    for item in items:
        if item.tag == "ternary_expr":
            ops.append("?:")
            continue
        if _is_op(item):
            ops.append(_op_name(item))
        else:
            vals.append(_build_swift_expr(item, env, line))
    if "?:" in ops and len(vals) >= 3:
        cond_e = vals[0]
        then_e = vals[1] if len(vals) > 1 else vals[0]
        else_e = vals[2] if len(vals) > 2 else vals[-1]
        node: dict[str, Any] = {"kind": "ternary", "cond": cond_e, "then": then_e, "else": else_e, "line": line}
        node["type"] = _infer_swift_type(node, env)
        return node
    if not ops or len(vals) != len(ops) + 1:
        return vals[0] if vals else {"kind": "raw", "name": "expr", "type": "Unknown", "line": line}

    def collapse(min_p: int, left: dict[str, Any], idx: int) -> tuple[dict[str, Any], int]:
        while idx < len(ops) and ops[idx] in BINARY_PRECEDENCE and BINARY_PRECEDENCE[ops[idx]] >= min_p:
            op = ops[idx]
            p = BINARY_PRECEDENCE[op]
            right = vals[idx + 1]
            idx += 1
            while idx < len(ops) and ops[idx] in BINARY_PRECEDENCE and BINARY_PRECEDENCE[ops[idx]] > p:
                right, idx = collapse(BINARY_PRECEDENCE[ops[idx]], right, idx)
            node: dict[str, Any] = {"kind": "binary", "op": op, "left": left, "right": right, "line": line}
            node["type"] = _infer_swift_type(node, env)
            left = node
        return left, idx

    root, _ = collapse(0, vals[0], 0)
    return root


def _collect_pattern_names(node: SExpr) -> list[str]:
    names: list[str] = []
    if node.tag == "pattern_named" and node.tokens:
        tok = node.tokens[0]
        if tok and tok != "_":
            names.append(tok)
    for ch in node.children:
        names.extend(_collect_pattern_names(ch))
    return names


def _extract_pattern_case_name(node: SExpr) -> str:
    if node.tag == "pattern_enum_element":
        return node.attrs.get("name", "") or (node.tokens[0] if node.tokens else "")
    if node.tag == "unresolved_member_expr":
        return node.attrs.get("name", "")
    if node.tag == "call_expr" and node.children:
        c0 = node.children[0]
        return c0.attrs.get("name") or c0.attrs.get("field") or ""
    for ch in node.children:
        found = _extract_pattern_case_name(ch)
        if found:
            return found
    return ""


def _build_swift_expr(node: SExpr, env: dict[str, str], default_line: int) -> dict[str, Any]:
    line = node.line_start or default_line
    tag = node.tag
    if tag == "unresolved_decl_ref_expr":
        name = node.attrs.get("name", "?")
        return {"kind": "ref", "name": name, "type": env.get(name, "Unknown"), "line": line}
    if tag == "declref_expr":
        decl = node.attrs.get("decl", "?")
        short = decl.split("@", 1)[0].split(".")[-1]
        return {"kind": "ref", "name": short, "type": env.get(short, "Unknown"), "line": line}
    if tag == "unresolved_member_expr":
        res: dict[str, Any] = {"kind": "member", "name": node.attrs.get("name", "?"), "line": line}
        res["type"] = _infer_swift_type(res, env)
        return res
    if tag == "integer_literal_expr":
        return {"kind": "literal", "litKind": "int", "value": node.attrs.get("value", "0"), "type": "Int", "line": line}
    if tag == "float_literal_expr":
        return {"kind": "literal", "litKind": "float", "value": node.attrs.get("value", "0.0"), "type": "Double", "line": line}
    if tag == "boolean_literal_expr":
        return {"kind": "literal", "litKind": "bool", "value": node.attrs.get("value", "false"), "type": "Bool", "line": line}
    if tag == "nil_literal_expr":
        return {"kind": "literal", "litKind": "nil", "value": "nil", "type": "Unknown", "line": line}
    if tag == "string_literal_expr":
        return {"kind": "literal", "litKind": "string", "value": node.attrs.get("value", "")[:26], "type": "String", "line": line}
    if tag == "interpolated_string_literal_expr":
        return {"kind": "literal", "litKind": "string", "value": "{…}", "type": "String", "line": line}
    if tag == "keypath_expr":
        parts = [c.attrs.get("field", "") for c in node.children if c.tag == "unresolved_dot_expr"]
        return {"kind": "literal", "litKind": "string", "value": "." + ".".join(p for p in parts if p), "type": "Unknown", "line": line}
    if tag in ("unresolved_dot_expr", "optional_evaluation_expr", "bind_optional_expr", "inject_into_optional_expr", "load_expr", "force_value_expr"):
        if tag == "unresolved_dot_expr":
            base = _build_swift_expr(node.children[0], env, line) if node.children else {"kind": "ref", "name": "?", "type": "Unknown", "line": line}
            res = {"kind": "field", "base": base, "field": node.attrs.get("field", "?"), "line": line}
            res["type"] = _infer_swift_type(res, env)
            return res
        return _build_swift_expr(node.children[0], env, line) if node.children else {"kind": "ref", "name": "?", "type": "Unknown", "line": line}
    if tag == "subscript_expr":
        base = _build_swift_expr(node.children[0], env, line) if node.children else {"kind": "ref", "name": "?", "type": "Unknown", "line": line}
        al = node.child("argument_list")
        idx_e = _build_swift_expr(al.children[0].children[0], env, line) if (al and al.children and al.children[0].children) else {"kind": "literal", "litKind": "int", "value": "0", "type": "Int", "line": line}
        return {"kind": "call", "callee": {"kind": "ref", "name": "at", "type": "Unknown", "line": line}, "args": [{"label": "", "value": base}, {"label": "", "value": idx_e}], "type": _infer_swift_type(base, env), "line": line}
    if tag == "prefix_unary_expr":
        op_node = next((c for c in node.children if c.tag == "unresolved_decl_ref_expr"), None)
        op = op_node.attrs.get("name", "!") if op_node else "!"
        al = node.child("argument_list")
        arg_n = al.children[0].children[0] if (al and al.children and al.children[0].children) else None
        arg = _build_swift_expr(arg_n, env, line) if arg_n else {"kind": "ref", "name": "?", "type": "Unknown", "line": line}
        res = {"kind": "unary", "op": op, "arg": arg, "line": line}
        res["type"] = _infer_swift_type(res, env)
        return res
    if tag in ("try_expr", "await_expr", "optional_try_expr", "force_try_expr"):
        inner = _build_swift_expr(node.children[0], env, line) if node.children else {"kind": "literal", "litKind": "empty", "value": "", "type": "Void", "line": line}
        kind_map = {"try_expr": "try", "await_expr": "await", "optional_try_expr": "opt_try", "force_try_expr": "force_try"}
        return {"kind": kind_map[tag], "arg": inner, "type": inner.get("type", "Unknown"), "line": line}
    if tag == "inout_expr":
        return _build_swift_expr(node.children[0], env, line) if node.children else {"kind": "ref", "name": "?", "type": "Unknown", "line": line}
    if tag == "array_expr":
        return {"kind": "array", "items": [_build_swift_expr(ch, env, line) for ch in node.children], "type": "Unknown", "line": line}
    if tag == "dictionary_expr":
        return {"kind": "literal", "litKind": "string", "value": "[:]", "type": "Unknown", "line": line}
    if tag == "tuple_expr":
        if node.children:
            return _build_swift_expr(node.children[0], env, line)
        return {"kind": "literal", "litKind": "empty", "value": "()", "type": "Void", "line": line}
    if tag == "closure_expr":
        b = node.child("brace_stmt")
        if b and b.children:
            return {"kind": "closure", "body": _build_swift_expr(b.children[0], env, line), "type": "Unknown", "line": line}
        return {"kind": "closure", "body": None, "type": "Void", "line": line}
    if tag == "type_expr":
        tn = next((c for c in node.children if c.tag.startswith("type_")), None)
        name = _format_type_node(tn) if tn else "Type"
        return {"kind": "ref", "name": name, "type": name, "line": line}
    if tag == "call_expr":
        callee = _build_swift_expr(node.children[0], env, line) if node.children else {"kind": "ref", "name": "?", "type": "Unknown", "line": line}
        al = node.child("argument_list")
        args: list[dict[str, Any]] = []
        if al:
            for a in al.children_of("argument"):
                vn = a.children[0] if a.children else SExpr(tag="integer_literal_expr")
                args.append({"label": a.attrs.get("label", ""), "value": _build_swift_expr(vn, env, line)})
        res = {"kind": "call", "callee": callee, "args": args, "line": line}
        res["type"] = _infer_swift_type(res, env)
        return res
    if tag == "sequence_expr":
        ai = next((i for i, c in enumerate(node.children) if c.tag == "assign_expr"), -1)
        if ai != -1:
            return {"kind": "assign", "target": _build_swift_expr(node.children[0], env, line), "value": _build_prec(node.children[ai + 1 :], env, line), "line": line}
        if any(c.tag in ("conditional_checked_cast_expr", "is_expr") for c in node.children):
            return {"kind": "match", "binding": "", "pattern": "type", "value": _build_swift_expr(node.children[0], env, line), "type": "Bool", "line": line}
        return _build_prec(node.children, env, line)
    if tag in ("optional_binding_condition", "pattern"):
        pb = node.child("pattern_binding")
        if pb:
            bindings = _collect_pattern_names(pb)
            case_name = _extract_pattern_case_name(pb)
            val = _build_swift_expr(node.children[1], env, line) if len(node.children) > 1 else {"kind": "ref", "name": "error", "type": "Error", "line": line}
            return {
                "kind": "match",
                "binding": ", ".join(bindings),
                "bindings": bindings,
                "pattern": case_name or "some",
                "value": val,
                "type": "Bool",
                "line": line,
            }
        pe = node.child("pattern_expr")
        if pe and pe.children:
            p = _build_swift_expr(pe.children[0], env, line)
            bindings = _collect_pattern_names(pe)
            val = _build_swift_expr(node.children[1], env, line) if len(node.children) > 1 else {"kind": "ref", "name": "error", "type": "Error", "line": line}
            pat_name = p.get("field") or p.get("name") or (p.get("callee", {}).get("name") if p.get("kind") == "call" else "case")
            return {
                "kind": "match",
                "binding": ", ".join(bindings),
                "bindings": bindings,
                "pattern": str(pat_name),
                "value": val,
                "type": "Bool",
                "line": line,
            }
    if tag == "switch_expr":
        return {"kind": "literal", "litKind": "string", "value": "switch", "type": "Bool", "line": line}
    return {"kind": "raw", "name": node.attrs.get("name", tag.replace("_expr", "")), "type": "Unknown", "line": line}


def _expr_first_line(node: SExpr) -> int:
    if node.line_start:
        return node.line_start
    for ch in node.children:
        f = _expr_first_line(ch)
        if f:
            return f
    return 0


def _unwrap_call(expr: dict[str, Any] | None) -> dict[str, Any] | None:
    cur = expr
    while cur and cur.get("kind") in ("try", "await", "opt_try", "force_try", "opt_eval"):
        cur = cur.get("arg")
    return cur if (cur and cur.get("kind") == "call") else None


CONFORMANCES: dict[str, str] = {
    "ServerPort": "ServerClient",
    "ServerClient": "ServerPort",
}

FIELD_TYPES: dict[str, str] = {
    "port": "ServerPort",
    "schedule": "PollSchedule",
}


def _resolve_swift_callee(
    call_expr: dict[str, Any] | None,
    known_fns: dict[str, str],
    current_owner: str,
    local_env: dict[str, str] | None = None,
) -> str | None:
    if not call_expr:
        return None
    c = call_expr.get("callee") or {}
    if c.get("kind") == "member":
        return None
    name = c.get("name") or c.get("field") or ""
    if not name:
        return None
    base = c.get("base") or {}
    bname = base.get("name") or base.get("field") or ""
    env = local_env or {}

    if bname == "self":
        candidates = [f"{current_owner}.{name}"]
        alt = CONFORMANCES.get(current_owner)
        if alt:
            candidates.append(f"{alt}.{name}")
        for candidate in candidates:
            if candidate in known_fns:
                return known_fns[candidate]
        return None

    if bname:
        candidates = [f"{bname}.{name}"]
        btype = env.get(bname) or FIELD_TYPES.get(bname) or ""
        if btype and btype != "Unknown":
            candidates.append(f"{btype}.{name}")
            alt = CONFORMANCES.get(btype)
            if alt:
                candidates.append(f"{alt}.{name}")
        for candidate in candidates:
            if candidate in known_fns:
                return known_fns[candidate]
        return None

    if name in env:
        return None

    candidates = [f"{current_owner}.{name}"]
    alt = CONFORMANCES.get(current_owner)
    if alt:
        candidates.append(f"{alt}.{name}")
    candidates.append(f"global.{name}")
    for candidate in candidates:
        if candidate in known_fns:
            return known_fns[candidate]
    return None


def _parse_swift_case_label(case_node: SExpr) -> str:
    labels: list[str] = []
    for li in case_node.children_of("case_label_item"):
        if li.attrs.get("is_default") == "1" or li.child("default_pattern") is not None:
            labels.append("default")
            continue
        pe = li.child("pattern_expr")
        if not pe:
            pb = li.child("pattern_binding")
            if pb and pb.children:
                pe = pb.children[0]
        if pe and pe.children:
            ch = pe.children[0]
            if ch.tag == "unresolved_member_expr":
                labels.append(ch.attrs.get("name", "case"))
            elif ch.tag == "call_expr" and ch.children:
                c0 = ch.children[0]
                labels.append(c0.attrs.get("name") or c0.attrs.get("field") or "case")
            elif ch.tag == "unresolved_dot_expr":
                labels.append(ch.attrs.get("field", "case"))
            else:
                labels.append("case")
        else:
            labels.append("default")
    return " | ".join(labels) or "case"


def _expr_line_span(node: SExpr, default_line: int) -> tuple[int, int]:
    lo = node.line_start or 0
    hi = node.line_end or lo
    for ch in node.children:
        cl, ch_hi = _expr_line_span(ch, 0)
        if cl and (not lo or cl < lo):
            lo = cl
        if ch_hi and ch_hi > hi:
            hi = ch_hi
    if not lo:
        lo = default_line
    if not hi:
        hi = lo
    return lo, hi


def _extract_trailing_closure_brace(node: SExpr) -> SExpr | None:
    if node.tag == "sequence_expr":
        ai = next((i for i, ch in enumerate(node.children) if ch.tag == "assign_expr"), -1)
        if ai != -1:
            for ch in node.children[ai + 1 :]:
                found = _extract_trailing_closure_brace(ch)
                if found:
                    return found
        return None
    call = node
    while call and call.tag in ("try_expr", "await_expr", "optional_try_expr", "force_try_expr"):
        call = call.children[0] if call.children else None
    if not call or call.tag != "call_expr":
        return None
    al = call.child("argument_list")
    if not al:
        return None
    args = al.children_of("argument")
    for a in reversed(args):
        for ch in a.children:
            if ch.tag == "closure_expr":
                b = ch.child("brace_stmt")
                if b and b.children:
                    return b
    return None


def _cover_span(covered: dict[int, int], start: int, end: int) -> None:
    if start <= 0:
        return
    hi = max(end, start)
    for ln in range(start, hi + 1):
        covered[ln] = 1


def _parse_swift_block(
    brace: SExpr,
    env: dict[str, str],
    covered: dict[int, int],
    raw_lines: list[str],
    known_fns: dict[str, str],
    current_owner: str,
    scope_id: str,
) -> list[dict[str, Any]]:
    stmts: list[dict[str, Any]] = []
    local_env = dict(env)
    if brace.line_start and 1 <= brace.line_start <= len(raw_lines):
        starts_with_open = raw_lines[brace.line_start - 1].rstrip().endswith("{")
        cursor = brace.line_start + 1 if starts_with_open else brace.line_start
    else:
        cursor = 1
    max_ln = brace.line_end - 1 if brace.line_end else len(raw_lines)

    for c in brace.children:
        ls, le = c.line_range()
        if c.tag == "pattern_binding_decl":
            entry = c.child("pattern_entry")
            if entry:
                pt = entry.child("pattern_typed")
                pn = (pt.child("pattern_named") if pt else entry.child("pattern_named"))
                vname = pn.tokens[0] if (pn and pn.tokens) else "?"
                init_n = entry.child("processed_init") or entry.child("original_init")
                init_e = _build_swift_expr(init_n.children[0], local_env, ls) if (init_n and init_n.children) else None
                vt = _format_type_node(next((x for x in pt.children if x.tag.startswith("type_")), SExpr(tag=""))) if (pt and any(x.tag.startswith("type_") for x in pt.children)) else (_infer_swift_type(init_e, local_env) if init_e else "Unknown")
                local_env[vname] = vt
                for ln in range(ls, (le or ls) + 1):
                    covered[ln] = 1
                stmts.append({
                    "id": f"{scope_id}:L{ls}",
                    "kind": "bind",
                    "name": vname,
                    "type": vt,
                    "value": init_e,
                    "calleeId": _resolve_swift_callee(_unwrap_call(init_e), known_fns, current_owner, local_env),
                    "line": ls,
                })
                cursor = max(cursor, (le or ls) + 1)
            continue

        if c.tag == "var_decl":
            if ls:
                covered[ls] = 1
                cursor = max(cursor, ls + 1)
            continue

        if c.tag == "func_decl":
            short = (c.tokens[0] if c.tokens else "fn").split("(", 1)[0]
            fb = c.child("brace_stmt")
            if ls and le:
                for ln in range(ls, le + 1):
                    covered[ln] = 1
                cursor = max(cursor, le + 1)
            body = _parse_swift_block(fb, local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:fn{ls}") if fb else []
            stmts.append({"id": f"{scope_id}:fn{ls}", "kind": "local_fn", "name": short, "body": body, "line": ls})
            continue

        if c.tag == "defer_stmt":
            fn = c.child("func_decl")
            fb = fn.child("brace_stmt") if fn else None
            if ls:
                covered[ls] = 1
            if le:
                covered[le] = 1
                cursor = max(cursor, le + 1)
            body = _parse_swift_block(fb, local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:def{ls}") if fb else []
            stmts.append({"id": f"{scope_id}:def{ls}", "kind": "defer", "body": body, "line": ls})
            continue

        if c.tag == "switch_stmt":
            subj = _build_swift_expr(c.children[0], local_env, ls) if c.children else {"kind": "ref", "name": "?", "type": "Unknown", "line": ls}
            covered[ls] = 1
            cases: list[dict[str, Any]] = []
            for idx, cn in enumerate(c.children_of("case_stmt")):
                cs, ce = cn.line_range()
                covered[cs] = 1
                lbl = _parse_swift_case_label(cn)
                case_bindings: list[str] = []
                for li in cn.children_of("case_label_item"):
                    for bn in _collect_pattern_names(li):
                        if bn not in case_bindings:
                            case_bindings.append(bn)
                case_env = dict(local_env)
                for bn in case_bindings:
                    case_env.setdefault(bn, "Unknown")
                cb = cn.child("brace_stmt")
                cbody = _parse_swift_block(cb, case_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:sw{ls}_{idx}") if cb else []
                if ce:
                    covered[ce] = 1
                cases.append({"label": lbl, "bindings": case_bindings, "body": cbody, "line": cs})
            if le:
                covered[le] = 1
                cursor = max(cursor, le + 1)
            stmts.append({"id": f"{scope_id}:sw{ls}", "kind": "switch", "subject": subj, "cases": cases, "line": ls})
            continue

        if c.tag == "guard_stmt":
            ca = c.child("conditions")
            ci = ca.children if ca else []
            if len(ci) == 1 and ci[0].tag == "array":
                ci = ci[0].children
            conds = [_build_swift_expr(ce, local_env, ls) for ce in ci]
            if len(conds) == 1:
                cond = conds[0]
            elif len(conds) > 1:
                cond = conds[0]
                for extra in conds[1:]:
                    cond = {"kind": "binary", "op": "&&", "left": cond, "right": extra, "type": "Bool", "line": ls}
            else:
                cond = {"kind": "literal", "litKind": "bool", "value": "true", "type": "Bool", "line": ls}
            eb = c.child("brace_stmt")
            _cover_span(covered, ls, eb.line_start if eb else ls)
            ebody = _parse_swift_block(eb, local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:g{ls}") if eb else []
            if le:
                covered[le] = 1
                cursor = max(cursor, le + 1)
            stmts.append({"id": f"{scope_id}:g{ls}", "kind": "guard", "cond": cond, "else": ebody, "line": ls})
            continue

        if c.tag == "for_each_stmt":
            pat = c.child("pattern") or c.child("pattern_named") or c.child("pattern_tuple")
            vname = "item"
            if pat:
                if pat.tag == "pattern_named" and pat.tokens:
                    vname = pat.tokens[0]
                elif pat.tag == "pattern_tuple":
                    tparts = [ch.tokens[0] for ch in pat.children_of("pattern_named") if ch.tokens]
                    if tparts:
                        vname = f"({', '.join(tparts)})"
                else:
                    pn = pat.child("pattern_named")
                    if pn and pn.tokens:
                        vname = pn.tokens[0]
            pat_entry = c.child("pattern_binding") or c.child("var_decl")
            if vname == "item" and pat_entry and pat_entry.tokens:
                vname = pat_entry.tokens[0]
            fb = c.child("brace_stmt")
            skip_tags = ("pattern", "pattern_named", "pattern_tuple", "pattern_typed", "pattern_binding", "var_decl", "brace_stmt", "where", "where_expr", "for_each_stmt")
            seq_candidates = [ch for ch in c.children if ch.tag not in skip_tags]
            seq_e = None
            for sn in seq_candidates:
                if sn.tag in ("sequence", "in_expr") and sn.children:
                    seq_e = _build_swift_expr(sn.children[0], local_env, ls)
                else:
                    seq_e = _build_swift_expr(sn, local_env, ls)
                if seq_e.get("kind") != "raw" and seq_e.get("name") not in ("", "?", "sequence_expr"):
                    break
                seq_e = None
            if seq_e is None:
                header_src = raw_lines[ls - 1].strip() if ls > 0 and ls <= len(raw_lines) else ""
                hm = re.search(r"\bin\s+(.+?)(?:\s+where\b|\s*\{|$)", header_src)
                if hm:
                    seq_e = {"kind": "ref", "name": hm.group(1).strip()[:28], "type": "Unknown", "line": ls}
                else:
                    seq_e = {"kind": "ref", "name": "items", "type": "Unknown", "line": ls}
            _cover_span(covered, ls, fb.line_start if fb else ls)
            body = _parse_swift_block(fb, {**local_env, vname: "Unknown"}, covered, raw_lines, known_fns, current_owner, f"{scope_id}:f{ls}") if fb else []
            if le:
                covered[le] = 1
                cursor = max(cursor, le + 1)
            stmts.append({"id": f"{scope_id}:f{ls}", "kind": "for", "var": vname, "iter": seq_e, "body": body, "line": ls})
            continue

        if c.tag == "while_stmt":
            ca = c.child("conditions")
            ci = ca.children if ca else []
            if len(ci) == 1 and ci[0].tag == "array":
                ci = ci[0].children
            cond = _build_swift_expr(ci[0], local_env, ls) if ci else {"kind": "literal", "litKind": "bool", "value": "true", "type": "Bool", "line": ls}
            covered[ls] = 1
            wb = c.child("brace_stmt")
            body = _parse_swift_block(wb, local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:w{ls}") if wb else []
            if le:
                covered[le] = 1
                cursor = max(cursor, le + 1)
            stmts.append({"id": f"{scope_id}:w{ls}", "kind": "while", "cond": cond, "body": body, "line": ls})
            continue

        if c.tag == "do_catch_stmt":
            covered[ls] = 1
            bb = c.child("body")
            try_body = _parse_swift_block(bb.children[0], local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:d{ls}") if (bb and bb.children and bb.children[0].tag == "brace_stmt") else []
            catches: list[dict[str, Any]] = []
            c_arr = c.child("catch_stmts")
            case_nodes: list[SExpr] = []
            if c_arr:
                inner = c_arr.children[0] if (len(c_arr.children) == 1 and c_arr.children[0].tag == "array") else c_arr
                case_nodes = inner.children_of("case_stmt")
            for idx, ch in enumerate(case_nodes):
                cs, ce = ch.line_range()
                covered[cs] = 1
                li = ch.child("case_label_item")
                wc = li.child("call_expr") if li else None
                we = _build_swift_expr(wc, {**local_env, "error": "Error"}, cs) if wc else None
                cb = ch.child("brace_stmt")
                cbody = _parse_swift_block(cb, {**local_env, "error": "Error"}, covered, raw_lines, known_fns, current_owner, f"{scope_id}:c{cs}") if cb else []
                if ce:
                    covered[ce] = 1
                catches.append({
                    "id": f"{scope_id}:c{cs}_{idx}",
                    "where": we,
                    "calleeId": _resolve_swift_callee(_unwrap_call(we), known_fns, current_owner, local_env),
                    "body": cbody,
                    "line": cs,
                })
            if le:
                covered[le] = 1
                cursor = max(cursor, le + 1)
            stmts.append({"id": f"{scope_id}:d{ls}", "kind": "try", "try": try_body, "catches": catches, "line": ls})
            continue

        if c.tag in ("sequence_expr", "try_expr", "await_expr", "optional_try_expr", "force_try_expr", "call_expr"):
            span_lo, span_hi = _expr_line_span(c, 0)
            line = span_lo
            if not line:
                while cursor <= max_ln and cursor <= len(raw_lines) and not raw_lines[cursor - 1].strip():
                    cursor += 1
                line = cursor
            cursor = max(cursor, (span_hi or line) + 1)
            expr = _build_swift_expr(c, local_env, line)
            _cover_span(covered, line, span_hi or line)
            closure_brace = _extract_trailing_closure_brace(c)
            if expr.get("kind") == "assign":
                te = expr["target"]
                if te.get("kind") == "field":
                    tname = te.get("field", "?")
                elif te.get("kind") == "call" and te.get("args"):
                    tname = te["args"][0]["value"].get("name", "item")
                else:
                    tname = te.get("name", "?")
                closure_body = _parse_swift_block(closure_brace, local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:cl{line}") if closure_brace else []
                stmts.append({
                    "id": f"{scope_id}:L{line}",
                    "kind": "assign",
                    "name": tname,
                    "type": local_env.get(tname, _infer_swift_type(expr["value"], local_env)),
                    "value": expr["value"],
                    "calleeId": _resolve_swift_callee(_unwrap_call(expr["value"]), known_fns, current_owner, local_env),
                    "closureBody": closure_body,
                    "line": line,
                })
            else:
                call = _unwrap_call(expr)
                closure_body = _parse_swift_block(closure_brace, local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:cl{line}") if closure_brace else []
                stmts.append({
                    "id": f"{scope_id}:L{line}",
                    "kind": "call",
                    "value": expr,
                    "type": _infer_swift_type(expr, local_env),
                    "calleeId": _resolve_swift_callee(call, known_fns, current_owner, local_env),
                    "closureBody": closure_body,
                    "line": line,
                })
            continue

        if c.tag == "if_stmt":
            ca = c.child("conditions")
            ci = ca.children if ca else []
            if len(ci) == 1 and ci[0].tag == "array":
                ci = ci[0].children
            conds = [_build_swift_expr(ce, local_env, ls) for ce in ci]
            if len(conds) == 1:
                cond = conds[0]
            elif len(conds) > 1:
                cond = conds[0]
                for extra in conds[1:]:
                    cond = {"kind": "binary", "op": "&&", "left": cond, "right": extra, "type": "Bool", "line": ls}
            else:
                cond = {"kind": "literal", "litKind": "bool", "value": "true", "type": "Bool", "line": ls}
            braces = [ch for ch in c.children if ch.tag in ("brace_stmt", "if_stmt")]
            _cover_span(covered, ls, braces[0].line_start if braces else ls)
            then_env = dict(local_env)
            if cond.get("kind") == "match" and cond.get("binding"):
                then_env[cond["binding"]] = cond.get("pattern", "Unknown")
            t_body = _parse_swift_block(braces[0], then_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:t{ls}") if braces else []
            e_body: list[dict[str, Any]] = []
            if len(braces) >= 2:
                en = braces[1]
                if en.tag == "if_stmt":
                    wrap = SExpr(tag="brace_stmt", children=[en], line_start=en.line_start, line_end=en.line_end)
                    e_body = _parse_swift_block(wrap, local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:e{ls}")
                    covered[en.line_start] = 1
                else:
                    if braces[0].line_end:
                        covered[braces[0].line_end] = 1
                    e_body = _parse_swift_block(en, local_env, covered, raw_lines, known_fns, current_owner, f"{scope_id}:e{ls}")
            if le:
                covered[le] = 1
                cursor = max(cursor, le + 1)
            stmts.append({"id": f"{scope_id}:i{ls}", "kind": "if", "cond": cond, "then": t_body, "else": e_body, "line": ls})
            continue

        if c.tag == "return_stmt":
            ve = _build_swift_expr(c.children[0], local_env, ls) if c.children else None
            for ln in range(ls, (le or ls) + 1):
                covered[ln] = 1
            cursor = max(cursor, (le or ls) + 1)
            stmts.append({
                "id": f"{scope_id}:r{ls}",
                "kind": "return",
                "type": _infer_swift_type(ve, local_env) if ve else "Void",
                "value": ve,
                "calleeId": _resolve_swift_callee(_unwrap_call(ve), known_fns, current_owner, local_env),
                "line": ls,
            })
            continue

        if c.tag == "throw_stmt":
            ve = _build_swift_expr(c.children[0], local_env, ls) if c.children else None
            covered[ls] = 1
            cursor = max(cursor, (le or ls) + 1)
            stmts.append({"id": f"{scope_id}:x{ls}", "kind": "throw", "type": "Error", "value": ve, "line": ls})
            continue

        if c.tag in ("break_stmt", "continue_stmt"):
            covered[ls] = 1
            cursor = max(cursor, ls + 1)
            stmts.append({"id": f"{scope_id}:bc{ls}", "kind": "flow_end", "name": c.tag.removesuffix("_stmt"), "line": ls})
            continue

    return stmts


def _iter_swift_members(root: SExpr) -> list[tuple[str, SExpr]]:
    out: list[tuple[str, SExpr]] = []
    for node in root.children:
        if node.tag in ("struct_decl", "class_decl", "actor_decl", "enum_decl", "extension_decl"):
            toks = [t for t in node.tokens if t != "unbound"]
            tname = toks[0] if toks else node.tag
            out.extend((tname, ch) for ch in node.children if ch.tag in ("constructor_decl", "func_decl"))
        elif node.tag == "func_decl":
            out.append(("global", node))
    return out


def _py_expr(node: ast.AST | None, line: int) -> dict[str, Any]:
    if node is None:
        return {"kind": "literal", "litKind": "empty", "value": "None", "type": "Unknown", "line": line}
    ln = getattr(node, "lineno", line)
    if isinstance(node, ast.Name):
        return {"kind": "ref", "name": node.id, "type": "Error" if "error" in node.id.lower() else ("Job" if node.id == "job" else "Unknown"), "line": ln}
    if isinstance(node, ast.Constant):
        if isinstance(node.value, bool):
            return {"kind": "literal", "litKind": "bool", "value": str(node.value).lower(), "type": "Bool", "line": ln}
        if isinstance(node.value, (int, float)):
            return {"kind": "literal", "litKind": "int", "value": str(node.value), "type": "Int", "line": ln}
        return {"kind": "literal", "litKind": "string", "value": str(node.value)[:26], "type": "String", "line": ln}
    if isinstance(node, ast.Attribute):
        return {"kind": "field", "base": _py_expr(node.value, ln), "field": node.attr, "type": "Bool" if node.attr in ("gone", "companion") else "Unknown", "line": ln}
    if isinstance(node, ast.UnaryOp):
        op = "!" if isinstance(node.op, ast.Not) else "-"
        return {"kind": "unary", "op": op, "arg": _py_expr(node.operand, ln), "type": "Bool" if op == "!" else "Int", "line": ln}
    if isinstance(node, ast.BoolOp):
        op = "&&" if isinstance(node.op, ast.And) else "||"
        cur = _py_expr(node.values[0], ln)
        for v in node.values[1:]:
            cur = {"kind": "binary", "op": op, "left": cur, "right": _py_expr(v, ln), "type": "Bool", "line": ln}
        return cur
    if isinstance(node, ast.Compare) and node.ops and node.comparators:
        op_map = {ast.Eq: "==", ast.NotEq: "!=", ast.Gt: ">", ast.GtE: ">=", ast.Lt: "<", ast.LtE: "<=", ast.Is: "==", ast.IsNot: "!=", ast.In: "in", ast.NotIn: "not in"}
        op = op_map.get(type(node.ops[0]), "==")
        return {"kind": "binary", "op": op, "left": _py_expr(node.left, ln), "right": _py_expr(node.comparators[0], ln), "type": "Bool", "line": ln}
    if isinstance(node, ast.BinOp):
        op_map = {ast.Add: "+", ast.Sub: "-", ast.Mult: "*", ast.Div: "/", ast.Mod: "%"}
        return {"kind": "binary", "op": op_map.get(type(node.op), "+"), "left": _py_expr(node.left, ln), "right": _py_expr(node.right, ln), "type": "Unknown", "line": ln}
    if isinstance(node, ast.Call):
        callee = _py_expr(node.func, ln)
        args = [{"label": "", "value": _py_expr(a, ln)} for a in node.args[:4]]
        return {"kind": "call", "callee": callee, "args": args, "type": "Unknown", "line": ln}
    if isinstance(node, ast.Lambda):
        return {"kind": "closure", "body": _py_expr(node.body, ln), "type": "Unknown", "line": ln}
    if isinstance(node, ast.Await):
        return {"kind": "await", "arg": _py_expr(node.value, ln), "type": "Unknown", "line": ln}
    if isinstance(node, ast.JoinedStr):
        return {"kind": "literal", "litKind": "string", "value": "f{…}", "type": "String", "line": ln}
    if isinstance(node, (ast.List, ast.Tuple, ast.Set)):
        return {"kind": "array", "items": [_py_expr(x, ln) for x in node.elts[:4]], "type": "Unknown", "line": ln}
    if isinstance(node, ast.Dict):
        return {"kind": "literal", "litKind": "string", "value": "{…}" if node.keys else "{}", "type": "Unknown", "line": ln}
    if isinstance(node, ast.Subscript):
        return {"kind": "call", "callee": {"kind": "ref", "name": "at", "type": "Unknown", "line": ln}, "args": [{"label": "", "value": _py_expr(node.value, ln)}, {"label": "", "value": _py_expr(node.slice, ln)}], "type": "Unknown", "line": ln}
    if isinstance(node, ast.IfExp):
        return {"kind": "ternary", "cond": _py_expr(node.test, ln), "then": _py_expr(node.body, ln), "else": _py_expr(node.orelse, ln), "type": "Unknown", "line": ln}
    if isinstance(node, (ast.ListComp, ast.SetComp, ast.GeneratorExp)):
        return {"kind": "literal", "litKind": "string", "value": "[…]", "type": "Unknown", "line": ln}
    if isinstance(node, ast.DictComp):
        return {"kind": "literal", "litKind": "string", "value": "{…}", "type": "Unknown", "line": ln}
    return {"kind": "raw", "name": type(node).__name__, "type": "Unknown", "line": ln}


def _resolve_py_callee(expr: dict[str, Any] | None, known_py: dict[str, str], mod: str) -> str | None:
    call = _unwrap_call(expr)
    if not call:
        return None
    c = call.get("callee") or {}
    name = c.get("name") or c.get("field") or ""
    bname = (c.get("base") or {}).get("name") or ""
    if bname == "_POOL" and name == "submit" and call.get("args"):
        first = call["args"][0].get("value") or {}
        target = first.get("name") or ""
        if target:
            for cand in (f"py:{mod}.{target}", target):
                if cand in known_py:
                    return known_py[cand]
        return None
    for cand in (f"py:{bname}.{name}", f"py:{mod}.{name}", name):
        if cand in known_py:
            return known_py[cand]
    return None


def _parse_py_block(stmts_ast: list[ast.stmt], covered: dict[int, int], known_py: dict[str, str], mod: str, scope_id: str) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for stmt in stmts_ast:
        ls = getattr(stmt, "lineno", 0)
        le = getattr(stmt, "end_lineno", ls)
        if ls:
            covered[ls] = 1
        if isinstance(stmt, ast.Assign) and stmt.targets:
            tgt = stmt.targets[0]
            tname = tgt.attr if isinstance(tgt, ast.Attribute) else (tgt.id if isinstance(tgt, ast.Name) else "value")
            val = _py_expr(stmt.value, ls)
            out.append({"id": f"{scope_id}:L{ls}", "kind": "assign" if isinstance(tgt, ast.Attribute) else "bind", "name": tname, "type": val.get("type", "Unknown"), "value": val, "calleeId": _resolve_py_callee(val, known_py, mod), "line": ls})
            for ln in range(ls, le + 1):
                covered[ln] = 1
        elif isinstance(stmt, ast.AnnAssign) and isinstance(stmt.target, ast.Name):
            val = _py_expr(stmt.value, ls) if stmt.value else None
            out.append({"id": f"{scope_id}:L{ls}", "kind": "bind", "name": stmt.target.id, "type": val.get("type", "Unknown") if val else "Unknown", "value": val, "calleeId": _resolve_py_callee(val, known_py, mod), "line": ls})
            for ln in range(ls, le + 1):
                covered[ln] = 1
        elif isinstance(stmt, ast.Expr):
            val = _py_expr(stmt.value, ls)
            out.append({"id": f"{scope_id}:L{ls}", "kind": "call", "value": val, "type": val.get("type", "Unknown"), "calleeId": _resolve_py_callee(val, known_py, mod), "line": ls})
            for ln in range(ls, le + 1):
                covered[ln] = 1
        elif isinstance(stmt, ast.If):
            out.append({
                "id": f"{scope_id}:i{ls}",
                "kind": "if",
                "cond": _py_expr(stmt.test, ls),
                "then": _parse_py_block(stmt.body, covered, known_py, mod, f"{scope_id}:t{ls}"),
                "else": _parse_py_block(stmt.orelse, covered, known_py, mod, f"{scope_id}:e{ls}"),
                "line": ls,
            })
        elif isinstance(stmt, (ast.With, ast.AsyncWith)):
            out.extend(_parse_py_block(stmt.body, covered, known_py, mod, f"{scope_id}:wi{ls}"))
        elif isinstance(stmt, (ast.For, ast.AsyncFor)):
            vn = stmt.target.id if isinstance(stmt.target, ast.Name) else "item"
            out.append({
                "id": f"{scope_id}:f{ls}",
                "kind": "for",
                "var": vn,
                "iter": _py_expr(stmt.iter, ls),
                "body": _parse_py_block(stmt.body, covered, known_py, mod, f"{scope_id}:f{ls}"),
                "line": ls,
            })
        elif isinstance(stmt, ast.While):
            out.append({
                "id": f"{scope_id}:w{ls}",
                "kind": "while",
                "cond": _py_expr(stmt.test, ls),
                "body": _parse_py_block(stmt.body, covered, known_py, mod, f"{scope_id}:w{ls}"),
                "line": ls,
            })
        elif isinstance(stmt, ast.Try):
            catches: list[dict[str, Any]] = []
            for idx, h in enumerate(stmt.handlers):
                hl = getattr(h, "lineno", ls)
                covered[hl] = 1
                if isinstance(h.type, ast.Tuple):
                    where_e: dict[str, Any] | None = {
                        "kind": "literal",
                        "litKind": "raw",
                        "value": " | ".join(getattr(x, "id", getattr(x, "attr", "err")) for x in h.type.elts),
                        "type": "Error",
                        "line": hl,
                    }
                else:
                    where_e = _py_expr(h.type, hl) if h.type else None
                catches.append({
                    "id": f"{scope_id}:c{hl}_{idx}",
                    "where": where_e,
                    "calleeId": None,
                    "body": _parse_py_block(h.body, covered, known_py, mod, f"{scope_id}:c{hl}"),
                    "line": hl,
                })
            out.append({
                "id": f"{scope_id}:d{ls}",
                "kind": "try",
                "try": _parse_py_block(stmt.body, covered, known_py, mod, f"{scope_id}:d{ls}"),
                "catches": catches,
                "line": ls,
            })
            if stmt.finalbody:
                out.append({
                    "id": f"{scope_id}:fin{ls}",
                    "kind": "defer",
                    "body": _parse_py_block(stmt.finalbody, covered, known_py, mod, f"{scope_id}:fin{ls}"),
                    "line": getattr(stmt.finalbody[0], "lineno", ls),
                })
        elif isinstance(stmt, ast.Return):
            ve = _py_expr(stmt.value, ls) if stmt.value else None
            out.append({
                "id": f"{scope_id}:r{ls}",
                "kind": "return",
                "type": ve.get("type", "Void") if ve else "Void",
                "value": ve,
                "calleeId": _resolve_py_callee(ve, known_py, mod),
                "line": ls,
            })
            for ln in range(ls, le + 1):
                covered[ln] = 1
        elif isinstance(stmt, ast.Raise):
            ve = _py_expr(stmt.exc, ls) if stmt.exc else None
            out.append({"id": f"{scope_id}:x{ls}", "kind": "throw", "type": "Error", "value": ve, "line": ls})
            for ln in range(ls, le + 1):
                covered[ln] = 1
        elif isinstance(stmt, (ast.FunctionDef, ast.AsyncFunctionDef)):
            out.append({
                "id": f"{scope_id}:fn{ls}",
                "kind": "local_fn",
                "name": stmt.name,
                "body": _parse_py_block(stmt.body, covered, known_py, mod, f"{scope_id}:fn{ls}"),
                "line": ls,
            })
    return out


def build_model() -> dict[str, Any]:
    swift_trees: list[tuple[Path, list[str], SExpr]] = []
    known_swift: dict[str, str] = {}
    type_roles: dict[str, str] = {}
    rel_paths = [str(p.relative_to(ROOT)) for p in SWIFT_FILES]
    for file_ir in parse_swift_files(ROOT, rel_paths):
        for td in file_ir.types:
            type_roles[td.name] = classify_type_role(td)
    for path in SWIFT_FILES:
        raw_lines = path.read_text(encoding="utf-8").splitlines()
        root = _parse_swift_dump(path)
        swift_trees.append((path, raw_lines, root))
        for owner, ch in _iter_swift_members(root):
            short = (ch.tokens[0] if ch.tokens else ch.tag).split("(", 1)[0]
            if short in ("deinit", "hash", "encode", "debugDescription", "description"):
                continue
            fid = f"{owner}.{short}"
            known_swift[fid] = fid

    py_trees: list[tuple[str, Path, list[str], ast.Module]] = []
    known_py: dict[str, str] = {}
    http_routes: dict[tuple[str, str], str] = {}
    for mod, path in PYTHON_FILES:
        raw_lines = path.read_text(encoding="utf-8").splitlines()
        tree = ast.parse("\n".join(raw_lines), filename=str(path))
        py_trees.append((mod, path, raw_lines, tree))
        for node in tree.body:
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                fid = f"py:{mod}.{node.name}"
                known_py[fid] = fid
                known_py.setdefault(node.name, fid)
                for dec in node.decorator_list:
                    if isinstance(dec, ast.Call) and isinstance(dec.func, ast.Attribute) and dec.func.attr in ("get", "post", "put", "delete", "patch") and dec.args and isinstance(dec.args[0], ast.Constant) and isinstance(dec.args[0].value, str):
                        http_routes[(dec.func.attr.upper(), _norm_http_path(dec.args[0].value))] = fid

    functions: dict[str, dict[str, Any]] = {}
    state_fields: list[dict[str, str]] = [
        {"name": "jobs", "type": "ImportJob"},
        {"name": "running", "type": "Unknown"},
        {"name": "shownJobID", "type": "UUID"},
        {"name": "stallDeadline", "type": "ContinuousClock.Instant"},
        {"name": "backoffSteps", "type": "Int"},
        {"name": "reconnectSteps", "type": "Int"},
    ]

    total = 0
    missed = 0
    missed_samples: list[str] = []

    for path, raw_lines, root in swift_trees:
        covered: dict[int, int] = {}
        ranges: list[tuple[int, int]] = []
        for owner, ch in _iter_swift_members(root):
            short = (ch.tokens[0] if ch.tokens else ch.tag).split("(", 1)[0]
            if short in ("deinit", "hash", "encode", "debugDescription", "description"):
                continue
            brace = ch.child("brace_stmt")
            if brace is None:
                continue
            fid = f"{owner}.{short}"
            if fid in functions:
                continue
            ranges.append((ch.line_start, ch.line_end))
            ptypes = _extract_param_types(raw_lines, ch.line_start, brace.line_start)
            env = {f["name"]: f["type"] for f in state_fields}
            params: list[dict[str, str]] = []
            plist = ch.child("parameter_list")
            if plist:
                for p in plist.children_of("parameter"):
                    pn = p.tokens[0] if p.tokens else "?"
                    pt = ptypes.get(pn, "Unknown")
                    env[pn] = pt
                    params.append({"name": pn, "type": pt})
            res_node = ch.child("result")
            ret_type = _format_type_node(res_node) if res_node else ("Void" if ch.tag == "func_decl" else owner)
            for ln in range(ch.line_start, brace.line_start + 1):
                covered[ln] = 1
            covered[ch.line_end] = 1
            body = _parse_swift_block(brace, env, covered, raw_lines, known_swift, owner, fid)

            src_chunk = "\n".join(raw_lines[ch.line_start - 1 : ch.line_end])
            http_target = None
            http_label = None
            hm = HTTP_PATH_RE.search(src_chunk)
            if hm:
                mm = HTTP_METHOD_RE.search(src_chunk)
                method = mm.group(1) if mm else "GET"
                norm_p = _norm_http_path(hm.group(1))
                http_label = f"{method} {norm_p}"
                http_target = http_routes.get((method, norm_p))

            src_map = {str(ln): raw_lines[ln - 1] for ln in range(max(1, ch.line_start), min(len(raw_lines), ch.line_end) + 1)}
            role = type_roles.get(owner, "Reducer" if short == "importReduce" else "Algorithm")
            functions[fid] = {
                "id": fid,
                "name": short,
                "owner": owner,
                "role": role,
                "file": path.name,
                "lang": "swift",
                "params": params,
                "returnType": ret_type,
                "http": http_label,
                "httpTarget": http_target,
                "body": body,
                "line": ch.line_start,
                "endLine": ch.line_end,
                "src": src_map,
            }

        for s, e in ranges:
            for ln in range(s, e + 1):
                st = raw_lines[ln - 1].strip()
                if not st or st.startswith("//"):
                    continue
                total += 1
                if st not in ("}", "break", "continue") and not covered.get(ln):
                    missed += 1
                    if len(missed_samples) < 12:
                        missed_samples.append(f"{path.name}:{ln} :: {st}")

    for mod, path, raw_lines, tree in py_trees:
        covered: dict[int, int] = {}
        ranges: list[tuple[int, int]] = []
        for node in tree.body:
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            fid = f"py:{mod}.{node.name}"
            ls = node.lineno
            le = node.end_lineno or ls
            ranges.append((ls, le))
            covered[ls] = 1
            body = _parse_py_block(node.body, covered, known_py, mod, fid)
            params = [{"name": a.arg, "type": "Job" if a.arg == "job" else "Unknown"} for a in node.args.args[:6]]
            src_map = {str(ln): raw_lines[ln - 1] for ln in range(max(1, ls), min(len(raw_lines), le) + 1)}
            functions[fid] = {
                "id": fid,
                "name": node.name,
                "owner": mod,
                "role": "Endpoint" if mod == "service" else "Worker",
                "file": path.name,
                "lang": "python",
                "params": params,
                "returnType": "Job" if node.name in ("submit", "_job") else "Void",
                "http": None,
                "httpTarget": None,
                "body": body,
                "line": ls,
                "endLine": le,
                "src": src_map,
            }
        for s, e in ranges:
            for ln in range(s, e + 1):
                st = raw_lines[ln - 1].strip()
                if not st or st.startswith("#") or st.startswith(('"""', "'''")):
                    continue
                total += 1
                if not covered.get(ln):
                    missed += 1
                    if len(missed_samples) < 12:
                        missed_samples.append(f"{path.name}:{ln} :: {st}")

    entry_callers = _collect_entry_callers()
    return {
        "entry": "ImportJobs.send",
        "entryCallers": entry_callers,
        "typeColors": TYPE_COLORS,
        "stateFields": state_fields,
        "functions": functions,
        "coverage": {"mapped": total - missed, "total": total, "missed": missed_samples},
    }


ENTRY_HEAD_RE = re.compile(r"\b(?:imports|importJobs)\.send\s*\(")


def _extract_balanced_call_arg(line: str, open_paren_idx: int) -> str:
    depth = 0
    for idx in range(open_paren_idx, len(line)):
        ch = line[idx]
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return line[open_paren_idx + 1 : idx].strip()
    return line[open_paren_idx + 1 :].strip()


def _collect_entry_callers() -> list[dict[str, Any]]:
    callers: list[dict[str, Any]] = []
    app_dir = ROOT / "App" / "REED"
    for path in sorted(app_dir.rglob("*.swift")):
        if path.name == "ImportJobs.swift":
            continue
        lines = path.read_text(encoding="utf-8").splitlines()
        for idx, line in enumerate(lines, start=1):
            m = ENTRY_HEAD_RE.search(line)
            if not m:
                continue
            call_arg = _extract_balanced_call_arg(line, m.end() - 1)
            case_name = call_arg.lstrip(".").split("(", 1)[0]
            callers.append({
                "id": f"entry:{path.stem}:{idx}",
                "name": path.stem,
                "file": path.name,
                "line": idx,
                "caseName": case_name,
                "callArg": call_arg,
                "calls": [call_arg],
                "lines": [idx],
                "code": [f"L{idx}: {line.strip()}"],
                "role": "View",
            })
    return callers


def main() -> int:
    model = build_model()
    DEFAULT_OUT.parent.mkdir(parents=True, exist_ok=True)
    DEFAULT_OUT.write_text(render_html(model), encoding="utf-8")
    cov = model["coverage"]
    print(f"wrote {DEFAULT_OUT} | functions: {len(model['functions'])} | coverage: {cov['mapped']}/{cov['total']} | missed: {cov['total'] - cov['mapped']}")
    for m in cov["missed"]:
        print("  MISS:", m)
    if "--open" in sys.argv:
        subprocess.run(["open", str(DEFAULT_OUT)], check=False)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
