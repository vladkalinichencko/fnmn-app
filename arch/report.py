"""Terminal scorecard and Tufte-style interactive HTML map renderer for arch/."""

from __future__ import annotations

from collections import Counter
import html
import json
from pathlib import Path

from rules import AuditResult


def format_terminal_report(result: AuditResult) -> str:
    errors = [v for v in result.violations if v.severity == "error"]
    warnings = [v for v in result.violations if v.severity != "error"]
    by_rule = Counter(v.rule for v in errors)
    warn_by_rule = Counter(v.rule for v in warnings)

    status = "GREEN" if not errors else f"RED ({len(errors)} error(s), {len(warnings)} warning(s))"
    lines = [
        f"ARCH VERIFIER: {status} across {result.file_count} files",
        "-" * 72,
    ]
    all_rules = [
        "graph_cycles",
        "layer_direction",
        "engine_purity",
        "boundary_isolation",
        "level_separation",
        "unified_primitives",
        "swiftui_hot_path",
        "file_role_cohesion",
        "python_hygiene",
    ]
    for rule in all_rules:
        e_count = by_rule.get(rule, 0)
        w_count = warn_by_rule.get(rule, 0)
        mark = "OK  " if e_count == 0 else "FAIL"
        extra = f" (+{w_count} warn)" if w_count else ""
        lines.append(f"  [{mark}] {rule:<22s} {e_count:3d} error(s){extra}")

    if result.violations:
        lines.append("-" * 72)
        current_rule = None
        for v in result.violations:
            if v.rule != current_rule:
                current_rule = v.rule
                lines.append(f"\n== {current_rule} ==")
            loc = f"{v.file_path}:{v.line}" if v.line > 0 else v.file_path
            tag = "ERR " if v.severity == "error" else "WARN"
            lines.append(f"  [{tag}] {loc} :: {v.message}")

    return "\n".join(lines)


def render_html_map(result: AuditResult, manifest: dict) -> str:
    layers: dict[str, int] = manifest["layers"]
    reusable = set(manifest["reusable_modules"])
    errors = [v for v in result.violations if v.severity == "error"]
    warnings = [v for v in result.violations if v.severity != "error"]

    by_layer: dict[int, list[str]] = {i: [] for i in range(5)}
    present_modules = set(result.module_roles.keys())
    for edge in result.swift_edges:
        present_modules.add(edge.source)
        present_modules.add(edge.target)

    for mod in sorted(present_modules):
        layer = layers.get(mod, 2)
        by_layer.setdefault(layer, []).append(mod)

    layer_names = {
        4: "Layer 4 · App Shells",
        3: "Layer 3 · Features & Screens",
        2: "Layer 2 · REED Domain & Services",
        1: "Layer 1 · Reusable 4L Engines",
        0: "Layer 0 · Primitives & Design System",
    }

    bad_edges = [e for e in result.swift_edges if e.is_cycle or e.is_upward or e.is_sideways]
    ok_edges = [e for e in result.swift_edges if not (e.is_cycle or e.is_upward or e.is_sideways)]

    mod_errors = Counter(v.module for v in errors)
    layer_cards_html: list[str] = []
    for layer_num in (4, 3, 2, 1, 0):
        mods = by_layer.get(layer_num, [])
        chips: list[str] = []
        for mod in mods:
            err_n = mod_errors.get(mod, 0)
            roles = result.module_roles.get(mod, {})
            role_summary = ", ".join(f"{k}:{v}" for k, v in sorted(roles.items())[:3])
            border = "border-color: var(--error);" if err_n else "border-color: var(--card-border);"
            badge = (
                f'<span class="text-[var(--error)] font-semibold">{err_n} err</span>'
                if err_n
                else '<span class="text-[var(--success)]">clean</span>'
            )
            tag_4l = ' <span class="text-[var(--primary)]">4L</span>' if mod in reusable else ""
            chips.append(
                f'<div class="rounded-md border bg-[var(--card)] px-2.5 py-1.5 text-xs space-y-0.5" style="{border}">'
                f'<div class="flex items-center justify-between gap-2"><span class="font-medium">{html.escape(mod)}{tag_4l}</span>{badge}</div>'
                f'<div class="text-[var(--muted-foreground)] truncate">{html.escape(role_summary or "empty")}</div>'
                f"</div>"
            )
        if not chips:
            chips.append('<div class="text-xs text-[var(--muted-foreground)] italic">Not yet extracted</div>')
        layer_cards_html.append(
            f'<div class="space-y-1.5">'
            f'<div class="text-xs font-semibold text-[var(--muted-foreground)]">{html.escape(layer_names[layer_num])}</div>'
            f'<div class="grid grid-cols-2 sm:grid-cols-4 gap-2">{"".join(chips)}</div>'
            f"</div>"
        )

    bad_edge_rows = []
    for e in bad_edges:
        flags = []
        if e.is_cycle:
            flags.append("CYCLE")
        if e.is_upward:
            flags.append("UPWARD")
        if e.is_sideways:
            flags.append("SIDEWAYS")
        syms = ", ".join(e.symbols[:4])
        bad_edge_rows.append(
            f'<div class="flex flex-wrap items-center justify-between gap-2 rounded border border-[var(--error)]/40 bg-[var(--error)]/5 px-2.5 py-1.5 text-xs">'
            f'<span class="font-medium">{html.escape(e.source)} → {html.escape(e.target)}</span>'
            f'<span class="text-[var(--muted-foreground)]">{html.escape(syms)}</span>'
            f'<span class="text-[var(--error)] font-semibold">{html.escape(" · ".join(flags))}</span>'
            f"</div>"
        )

    status_color = "var(--success)" if not errors else "var(--error)"
    status_label = "GREEN" if not errors else f"RED · {len(errors)} errors · {len(warnings)} warnings"

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <script src="https://www.gstatic.com/antigravity/web/dev/tailwindcss.min.js"></script>
</head>
<body class="bg-transparent text-[var(--foreground)] antialiased p-0 m-0">
  <div class="p-4 max-w-5xl mx-auto space-y-5">
    <div class="flex flex-wrap items-center justify-between gap-3 pb-3 border-b border-[var(--card-border)]">
      <div>
        <h1 class="text-base font-semibold">REED Architecture Verifier</h1>
        <p class="text-xs text-[var(--muted-foreground)]">{result.file_count} files parsed · {len(ok_edges)} clean downward edges · {len(bad_edges)} graph violations</p>
      </div>
      <span class="text-xs font-semibold px-3 py-1 rounded-full border" style="color:{status_color};border-color:{status_color};">{html.escape(status_label)}</span>
    </div>

    <div class="space-y-4">
      {"".join(layer_cards_html)}
    </div>

    <div class="space-y-2 pt-2 border-t border-[var(--card-border)]">
      <div class="text-xs font-semibold text-[var(--error)]">Graph Violations ({len(bad_edges)})</div>
      <div class="space-y-1.5">{"".join(bad_edge_rows) or '<div class="text-xs text-[var(--success)]">Zero cycles or layer violations.</div>'}</div>
    </div>
  </div>
</body>
</html>
"""


def write_json_report(result: AuditResult, output_path: Path) -> None:
    payload = {
        "file_count": result.file_count,
        "errors": sum(1 for v in result.violations if v.severity == "error"),
        "warnings": sum(1 for v in result.violations if v.severity != "error"),
        "violations": [v.__dict__ for v in result.violations],
        "swift_edges": [e.__dict__ for e in result.swift_edges],
        "python_edges": [e.__dict__ for e in result.python_edges],
        "module_roles": result.module_roles,
    }
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")
