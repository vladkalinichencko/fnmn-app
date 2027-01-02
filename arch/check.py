#!/usr/bin/env python3
"""Architectural grammar verifier and map generator for REED.

    python3 arch/check.py                 # full Swift + Python AST audit
    python3 arch/check.py --rule graph_cycles
    python3 arch/check.py --html          # also write visual map to ~/Library/Application Support/REED/arch/map.html
    python3 arch/check.py --json          # write machine-readable audit to ~/Library/Application Support/REED/arch/audit.json
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

ARCH_DIR = Path(__file__).resolve().parent
ROOT = ARCH_DIR.parent
if str(ARCH_DIR) not in sys.path:
    sys.path.insert(0, str(ARCH_DIR))

from explorer import build_explorer_model, render_explorer_html
from python_ast import parse_python_server
from report import format_terminal_report, render_html_map, write_json_report
from rules import AuditResult, run_audit
from swift_ast import discover_swift_files, parse_swift_files


def default_output_dir() -> Path:
    return Path.home() / "Library" / "Application Support" / "REED" / "arch"


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify REED architectural grammar.")
    parser.add_argument("--manifest", default=str(ARCH_DIR / "manifest.json"))
    parser.add_argument("--rule", nargs="*", help="Filter output to specific rule names.")
    parser.add_argument("--html", action="store_true", help="Write interactive HTML map outside repo.")
    parser.add_argument("--html-out", help="Custom output path for HTML map.")
    parser.add_argument("--json", action="store_true", help="Write JSON audit outside repo.")
    parser.add_argument("--explore", action="store_true", help="Write call-centric inline explorer HTML outside repo.")
    args = parser.parse_args()

    manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
    swift_paths = discover_swift_files(ROOT, manifest["swift_roots"])
    swift_ir = parse_swift_files(ROOT, swift_paths)
    python_ir = parse_python_server(ROOT, manifest["python_root"])

    result = run_audit(swift_ir, python_ir, manifest)
    if args.rule:
        wanted = set(args.rule)
        result = AuditResult(
            violations=[v for v in result.violations if v.rule in wanted],
            swift_edges=result.swift_edges,
            python_edges=result.python_edges,
            module_roles=result.module_roles,
            file_count=result.file_count,
            coverage=result.coverage,
        )

    print(format_terminal_report(result))

    if args.html or args.html_out:
        html_path = Path(args.html_out) if args.html_out else default_output_dir() / "map.html"
        html_path.parent.mkdir(parents=True, exist_ok=True)
        html_path.write_text(render_html_map(result, manifest), encoding="utf-8")
        print(f"\nHTML map written to: {html_path}")

    if args.json:
        json_path = default_output_dir() / "audit.json"
        write_json_report(result, json_path)
        print(f"JSON audit written to: {json_path}")

    if args.explore:
        explorer_path = default_output_dir() / "explorer.html"
        explorer_path.parent.mkdir(parents=True, exist_ok=True)
        model = build_explorer_model(swift_ir, manifest)
        explorer_path.write_text(render_explorer_html(model), encoding="utf-8")
        print(f"Call-Flow Explorer written to: {explorer_path}")

    error_count = sum(1 for v in result.violations if v.severity == "error")
    return 0 if error_count == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
