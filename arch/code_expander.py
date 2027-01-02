#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from pathlib import Path
from typing import Any

ARCH_DIR = Path(__file__).resolve().parent
if str(ARCH_DIR) not in sys.path:
    sys.path.insert(0, str(ARCH_DIR))

from wire_proto import build_model  # noqa: E402

DEFAULT_OUT = Path.home() / "Library" / "Application Support" / "REED" / "arch" / "expanded.txt"
DEFAULT_JSON = Path.home() / "Library" / "Application Support" / "REED" / "arch" / "expanded.json"


def _src_line(fn: dict[str, Any], line: int) -> str:
    src = fn.get("src") or {}
    return src.get(str(line), "").strip()


def _unwrap_expr_callees(expr: dict[str, Any] | None, out: list[str]) -> None:
    if not expr or not isinstance(expr, dict):
        return
    kind = expr.get("kind")
    if kind in ("try", "await", "opt_try", "force_try", "opt_eval"):
        _unwrap_expr_callees(expr.get("arg"), out)
        return
    if kind == "call":
        callee = expr.get("callee") or {}
        if callee.get("kind") != "member":
            cname = callee.get("name") or callee.get("field") or ""
            bname = (callee.get("base") or {}).get("name") or ""
            if bname and cname:
                out.append(f"{bname}.{cname}")
            elif cname:
                out.append(cname)
        for arg in expr.get("args") or []:
            _unwrap_expr_callees(arg.get("value"), out)
        return
    for key in ("arg", "left", "right", "cond", "then", "else", "value", "body"):
        if key in expr:
            _unwrap_expr_callees(expr.get(key), out)


def _match_fn(name: str, functions: dict[str, dict[str, Any]], owner: str, param_names: frozenset[str] = frozenset()) -> str | None:
    if "." not in name and name in param_names:
        return None
    if "." in name:
        head, tail = name.split(".", 1)
        if head == "self":
            candidates: tuple[str, ...] = (f"{owner}.{tail}", f"ServerClient.{tail}" if owner == "ServerPort" else "")
        elif head == "port":
            candidates = (f"ServerClient.{tail}", f"ServerPort.{tail}")
        elif head == "schedule":
            candidates = (f"PollSchedule.{tail}",)
        else:
            candidates = (name, f"py:{name}")
        for cand in candidates:
            if cand and cand in functions:
                return cand
        return None
    for cand in (f"{owner}.{name}", f"ServerPort.{name}" if owner == "ServerClient" else "", f"global.{name}", f"py:service.{name}", f"py:jobs.{name}"):
        if cand and cand in functions:
            return cand
    return None


def _emit(out: list[str], depth: int, text: str, loc: str = "") -> None:
    pad = "  " * depth
    if loc:
        out.append(f"{pad}{text:<88}  // {loc}")
    else:
        out.append(f"{pad}{text}")


def _fmt_args_hint(expr: dict[str, Any] | None) -> str:
    cur = expr
    while cur and cur.get("kind") in ("try", "await", "opt_try", "force_try", "opt_eval"):
        cur = cur.get("arg")
    if not cur or cur.get("kind") != "call":
        return ""
    parts: list[str] = []
    for arg in cur.get("args") or []:
        val = arg.get("value") or {}
        label = arg.get("label") or ""
        vtxt = _mini_expr(val)
        if vtxt:
            parts.append(f"{label}: {vtxt}" if label else vtxt)
    return ", ".join(parts)


def _mini_expr(expr: dict[str, Any] | None) -> str:
    if not expr or not isinstance(expr, dict):
        return ""
    k = expr.get("kind")
    if k in ("try", "await", "opt_try", "force_try", "opt_eval"):
        return _mini_expr(expr.get("arg"))
    if k == "ref":
        return str(expr.get("name", ""))
    if k == "member":
        return f".{expr.get('name', '')}"
    if k == "literal":
        v = str(expr.get("value", ""))
        return f'"{v}"' if expr.get("litKind") == "string" else v
    if k == "field":
        b = _mini_expr(expr.get("base"))
        return f"{b}.{expr.get('field', '')}" if b else str(expr.get("field", ""))
    if k == "call":
        cn = (expr.get("callee") or {}).get("name") or (expr.get("callee") or {}).get("field") or "call"
        inner = _fmt_args_hint(expr)
        return f"{cn}({inner})"
    return ""


def _collect_local_fns(stmts: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    found: dict[str, dict[str, Any]] = {}
    for s in stmts:
        if s.get("kind") == "local_fn" and s.get("name"):
            found[str(s["name"])] = s
    return found


def _expand_fn(
    fid: str,
    model: dict[str, Any],
    on_stack: frozenset[str],
    depth: int,
    out: list[str],
    stats: dict[str, Any],
    call_args: str = "",
) -> None:
    functions = model["functions"]
    fn = functions.get(fid)
    if not fn:
        return
    if fid in on_stack:
        stats["cycles"] += 1
        _emit(out, depth, f"↻ cycle: {fid}({call_args})")
        return

    stats["expansions"][fid] += 1
    stats["max_depth"] = max(stats["max_depth"], depth)
    params = ", ".join(p["name"] for p in fn.get("params") or [])
    sig = f"{fid}({params})"
    bind_hint = f"  [args: {call_args}]" if call_args else ""
    _emit(out, depth, f"▼ {sig}{bind_hint}", f"{fn.get('file', '')}:{fn.get('line', 0)}")

    next_stack = on_stack | {fid}
    local_fns = _collect_local_fns(fn.get("body") or [])
    _expand_stmts(fn.get("body") or [], fn, model, next_stack, local_fns, depth + 1, out, stats)

    http_target = fn.get("httpTarget")
    if http_target and http_target in functions:
        _emit(out, depth + 1, f"⇄ HTTP {fn.get('http', '')} → {http_target}")
        _expand_fn(http_target, model, next_stack, depth + 2, out, stats)

    _emit(out, depth, f"▲ end {fid}")


def _expand_arg_helpers(
    stmt: dict[str, Any],
    fn: dict[str, Any],
    primary_callee: str | None,
    model: dict[str, Any],
    on_stack: frozenset[str],
    local_fns: dict[str, dict[str, Any]],
    depth: int,
    out: list[str],
    stats: dict[str, Any],
) -> None:
    expr = stmt.get("value")
    if not expr:
        return
    cur = expr
    while cur and cur.get("kind") in ("try", "await", "opt_try", "force_try", "opt_eval"):
        cur = cur.get("arg")
    if not cur or cur.get("kind") != "call":
        return
    owner = fn.get("owner", "")
    param_names = frozenset(p["name"] for p in fn.get("params") or [])
    seen: set[str] = set()
    for arg in cur.get("args") or []:
        names: list[str] = []
        _unwrap_expr_callees(arg.get("value"), names)
        for nm in names:
            short = nm.split(".")[-1]
            if short in local_fns and short not in seen:
                seen.add(short)
                lf = local_fns[short]
                lkey = f"{fn['id']}::{short}"
                if lkey in on_stack:
                    stats["cycles"] += 1
                    _emit(out, depth, f"↻ cycle: local {short}()")
                else:
                    stats["expansions"][lkey] += 1
                    _emit(out, depth, f"▼ local {short}()", f"{fn.get('file', '')}:{lf.get('line', 0)}")
                    _expand_stmts(lf.get("body") or [], fn, model, on_stack | {lkey}, local_fns, depth + 1, out, stats)
                    _emit(out, depth, f"▲ end local {short}")
                continue
            target = _match_fn(nm, model["functions"], owner, param_names)
            if target and target != primary_callee and target != fn["id"] and target not in seen:
                seen.add(target)
                _expand_fn(target, model, on_stack, depth, out, stats)


def _expand_stmts(
    stmts: list[dict[str, Any]],
    fn: dict[str, Any],
    model: dict[str, Any],
    on_stack: frozenset[str],
    local_fns: dict[str, dict[str, Any]],
    depth: int,
    out: list[str],
    stats: dict[str, Any],
) -> None:
    fid = fn["id"]
    file_name = fn.get("file", "")
    functions = model["functions"]

    for s in stmts:
        kind = s.get("kind")
        line = int(s.get("line") or 0)
        loc = f"{file_name}:{line}" if line else file_name
        raw = _src_line(fn, line)

        if kind == "local_fn":
            continue

        if kind == "if":
            _emit(out, depth, raw or f"if {_mini_expr(s.get('cond'))} {{", loc)
            _expand_stmts(s.get("then") or [], fn, model, on_stack, local_fns, depth + 1, out, stats)
            if s.get("else"):
                _emit(out, depth, "} else {")
                _expand_stmts(s.get("else") or [], fn, model, on_stack, local_fns, depth + 1, out, stats)
            _emit(out, depth, "}")
            continue

        if kind == "guard":
            _emit(out, depth, raw or f"guard {_mini_expr(s.get('cond'))} else {{", loc)
            _expand_stmts(s.get("else") or [], fn, model, on_stack, local_fns, depth + 1, out, stats)
            _emit(out, depth, "}")
            continue

        if kind == "switch":
            _emit(out, depth, raw or f"switch {_mini_expr(s.get('subject'))} {{", loc)
            for cs in s.get("cases") or []:
                cl = int(cs.get("line") or 0)
                crow = _src_line(fn, cl)
                _emit(out, depth + 1, crow or f"case {cs.get('label', '')}:", f"{file_name}:{cl}" if cl else "")
                _expand_stmts(cs.get("body") or [], fn, model, on_stack, local_fns, depth + 2, out, stats)
            _emit(out, depth, "}")
            continue

        if kind == "for":
            _emit(out, depth, raw or f"for {s.get('var', 'item')} in {_mini_expr(s.get('iter'))} {{", loc)
            _expand_stmts(s.get("body") or [], fn, model, on_stack, local_fns, depth + 1, out, stats)
            _emit(out, depth, "}")
            continue

        if kind == "while":
            _emit(out, depth, raw or f"while {_mini_expr(s.get('cond'))} {{", loc)
            _expand_stmts(s.get("body") or [], fn, model, on_stack, local_fns, depth + 1, out, stats)
            _emit(out, depth, "}")
            continue

        if kind == "try":
            _emit(out, depth, raw or "do {", loc)
            _expand_stmts(s.get("try") or [], fn, model, on_stack, local_fns, depth + 1, out, stats)
            for ct in s.get("catches") or []:
                cl = int(ct.get("line") or 0)
                crow = _src_line(fn, cl)
                _emit(out, depth, crow or "catch {", f"{file_name}:{cl}" if cl else "")
                if ct.get("calleeId") and ct["calleeId"] in functions:
                    _expand_fn(ct["calleeId"], model, on_stack, depth + 1, out, stats)
                _expand_stmts(ct.get("body") or [], fn, model, on_stack, local_fns, depth + 1, out, stats)
            _emit(out, depth, "}")
            continue

        if kind == "defer":
            _emit(out, depth, raw or "defer / finally {", loc)
            _expand_stmts(s.get("body") or [], fn, model, on_stack, local_fns, depth + 1, out, stats)
            _emit(out, depth, "}")
            continue

        _emit(out, depth, raw or str(s.get("name") or kind), loc)

        callee_id = s.get("calleeId")
        val = s.get("value")
        call_short = ""
        cur = val
        while cur and cur.get("kind") in ("try", "await", "opt_try", "force_try", "opt_eval"):
            cur = cur.get("arg")
        if cur and cur.get("kind") == "call":
            cnode = cur.get("callee") or {}
            call_short = str(cnode.get("name") or cnode.get("field") or "")

        if call_short and call_short in local_fns:
            lf = local_fns[call_short]
            lkey = f"{fid}::{call_short}"
            args_hint = _fmt_args_hint(val)
            if lkey in on_stack:
                stats["cycles"] += 1
                _emit(out, depth + 1, f"↻ cycle: local {call_short}({args_hint})")
            else:
                stats["expansions"][lkey] += 1
                _emit(out, depth + 1, f"▼ local {call_short}({args_hint})", f"{file_name}:{lf.get('line', 0)}")
                _expand_stmts(lf.get("body") or [], fn, model, on_stack | {lkey}, local_fns, depth + 2, out, stats)
                _emit(out, depth + 1, f"▲ end local {call_short}")
        elif callee_id and callee_id in functions:
            _expand_fn(callee_id, model, on_stack, depth + 1, out, stats, _fmt_args_hint(val))

        _expand_arg_helpers(s, fn, callee_id, model, on_stack, local_fns, depth + 1, out, stats)

        if s.get("closureBody"):
            _expand_stmts(s["closureBody"], fn, model, on_stack, local_fns, depth + 1, out, stats)


def expand_all(model: dict[str, Any], entry: str) -> tuple[str, dict[str, Any]]:
    out: list[str] = []
    stats: dict[str, Any] = {
        "entry": entry,
        "expansions": Counter(),
        "cycles": 0,
        "max_depth": 0,
    }

    callers = model.get("entryCallers") or []
    if callers:
        out.append("ENTRY TRIGGERS (real call sites in App/REED/):")
        out.extend(
            f"  • {ec['file']}  {code_line}"
            for ec in callers
            for code_line in ec.get("code") or []
        )
        out.append("")

    _expand_fn(entry, model, frozenset(), 0, out, stats)
    text = "\n".join(out) + "\n"
    stats_out = {
        "entry": entry,
        "expanded_lines": len(out),
        "unique_functions_expanded": len(stats["expansions"]),
        "total_expansions": sum(stats["expansions"].values()),
        "cycles": stats["cycles"],
        "max_depth": stats["max_depth"],
        "most_expanded": stats["expansions"].most_common(),
        "model_coverage": model["coverage"],
    }
    return text, stats_out


def main() -> int:
    parser = argparse.ArgumentParser(description="Expand execution flow inline from AST with zero depth limits.")
    parser.add_argument("--entry", default="ImportJobs.send", help="Entry function ID")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="Output text file path")
    parser.add_argument("--json", type=Path, default=DEFAULT_JSON, help="Output stats JSON path")
    args = parser.parse_args()

    model = build_model()
    text, stats = expand_all(model, args.entry)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(text, encoding="utf-8")
    args.json.write_text(json.dumps(stats, indent=2, ensure_ascii=False), encoding="utf-8")

    print(
        f"wrote {args.out} | lines: {stats['expanded_lines']} | "
        f"unique fn: {stats['unique_functions_expanded']} | "
        f"total expansions: {stats['total_expansions']} | "
        f"cycles: {stats['cycles']} | max depth: {stats['max_depth']}"
    )
    print("most expanded:")
    for fid, count in stats["most_expanded"][:15]:
        print(f"  {count:3d}x  {fid}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
