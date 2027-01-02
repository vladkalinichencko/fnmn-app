"""Pure architectural grammar rules over Swift and Python AST IR."""

from __future__ import annotations

from collections import defaultdict, deque
from dataclasses import dataclass, field
import re

from grammar import (
    BUDGETS,
    CAPABILITY_MATRIX,
    NONDETERMINISM_RE,
    SWIFTUI_PROPERTY_ATTRS,
    TASK_SPAWN_RE,
    classify_statement,
    is_forbidden_role_pair,
)
from python_ast import PythonFileIR
from swift_ast import SwiftFileIR, TypeDecl, is_pure_reducer_or_selector


@dataclass(frozen=True)
class Violation:
    rule: str
    severity: str
    module: str
    file_path: str
    line: int
    symbol: str
    message: str


@dataclass
class EdgeInfo:
    source: str
    target: str
    symbols: list[str]
    is_cycle: bool = False
    is_upward: bool = False
    is_sideways: bool = False


@dataclass
class AuditResult:
    violations: list[Violation]
    swift_edges: list[EdgeInfo]
    python_edges: list[EdgeInfo]
    module_roles: dict[str, dict[str, int]]
    file_count: int
    coverage: dict[str, int] = field(default_factory=dict)


MANUAL_EPOCH_RE = re.compile(
    r"\b(?:requestID|seekID|generation|loadToken|refreshToken|checkID|nextSeekID|current)\s*\+=\s*1\b"
)
IS_LOADING_PROP_RE = re.compile(
    r"\b(?:var|@State\s+(?:private\s+)?var)\s+(?:isLoading|isSaving|isFetching|isRefreshing)\s*(?::\s*Bool|\s*=\s*(?:true|false))\b"
)
MANUAL_TASK_REPLACE_RE = re.compile(r"(\w+(?:\[\w+\])?)\?\.cancel\(\)\s*\n\s*\1\s*=\s*Task")
FOREACH_ENUMERATED_RE = re.compile(r"ForEach\([^)]*\.enumerated\(\)")
RAW_APP_STORAGE_RE = re.compile(r'@AppStorage\s*\(\s*"')
VIEW_TASK_RE = re.compile(r"\bTask\s*(?:\([^)]*\))?\s*\{")
URL_SESSION_SHARED_RE = re.compile(r"\bURLSession\.shared\b")
LEGACY_TIMER_RE = re.compile(r"\bTimer\.")
FORCE_UNSAFE_RE = re.compile(r"\b(?:try|as)!(?!=)")
STDOUT_PRINT_RE = re.compile(r"(?<![A-Za-z0-9_.])print\s*\(")
TRIPLE_STR_RE = re.compile(r'""".*?"""', re.DOTALL)
SINGLE_STR_RE = re.compile(r'#+"(?:[^"]|"(?!#))*"#+|"(?:[^"\\]|\\.)*"')
COMMENT_RE = re.compile(r"//[^\n]*|/\*.*?\*/", re.DOTALL)
VIEW_BASES = {"View", "ViewModifier", "Scene"}


def _build_swift_graph(files: list[SwiftFileIR]) -> tuple[dict[tuple[str, str], set[str]], dict[str, str]]:
    owners: dict[str, set[str]] = defaultdict(set)
    for file_ir in files:
        for tdecl in file_ir.types:
            if tdecl.is_top_level and tdecl.access not in ("private", "fileprivate"):
                owners[tdecl.name].add(file_ir.module)

    unique_owner = {name: next(iter(mods)) for name, mods in owners.items() if len(mods) == 1}
    edges: dict[tuple[str, str], set[str]] = defaultdict(set)

    swiftui_std_types = {"Section", "Text", "Image", "Group", "Color", "Label", "Link"}
    for file_ir in files:
        imports_set = set(file_ir.imports)
        for ref in file_ir.type_refs:
            target = unique_owner.get(ref)
            if target and target != file_ir.module:
                if ref in swiftui_std_types and "SwiftUI" in imports_set and target not in imports_set:
                    continue
                edges[(file_ir.module, target)].add(ref)
        for imp in file_ir.imports:
            if imp != file_ir.module and imp in {f.module for f in files}:
                edges[(file_ir.module, imp)].add(f"import {imp}")

    return edges, unique_owner


def _check_swift_graph(
    edges: dict[tuple[str, str], set[str]],
    manifest: dict,
) -> tuple[list[Violation], list[EdgeInfo]]:
    layers: dict[str, int] = manifest["layers"]
    violations: list[Violation] = []
    edge_infos: list[EdgeInfo] = []
    reported_cycles: set[tuple[str, str]] = set()

    for (src, dst), syms in sorted(edges.items()):
        sym_list = sorted(syms)
        is_cycle = (dst, src) in edges
        src_layer = layers.get(src)
        dst_layer = layers.get(dst)
        is_upward = src_layer is not None and dst_layer is not None and src_layer < dst_layer
        is_sideways = src_layer is not None and dst_layer is not None and src_layer == dst_layer and src_layer == 3

        edge_infos.append(
            EdgeInfo(
                source=src,
                target=dst,
                symbols=sym_list,
                is_cycle=is_cycle,
                is_upward=is_upward,
                is_sideways=is_sideways,
            )
        )

        if is_cycle:
            pair = tuple(sorted((src, dst)))
            if pair not in reported_cycles:
                reported_cycles.add(pair)
                rev_syms = sorted(edges[(dst, src)])
                preview_a = ", ".join(sym_list[:4])
                preview_b = ", ".join(rev_syms[:4])
                violations.append(
                    Violation(
                        rule="topology",
                        severity="error",
                        module=src,
                        file_path=f"{src} <-> {dst}",
                        line=0,
                        symbol=f"{src}<->{dst}",
                        message=f"Mutual cycle: {src} -> {dst} ({preview_a}) and {dst} -> {src} ({preview_b})",
                    )
                )

        if is_upward:
            preview = ", ".join(sym_list[:5])
            violations.append(
                Violation(
                    rule="topology",
                    severity="error",
                    module=src,
                    file_path=f"{src} -> {dst}",
                    line=0,
                    symbol=sym_list[0] if sym_list else dst,
                    message=f"Upward dependency from layer {src_layer} ({src}) to layer {dst_layer} ({dst}): {preview}",
                )
            )
        elif is_sideways:
            preview = ", ".join(sym_list[:5])
            violations.append(
                Violation(
                    rule="topology",
                    severity="error",
                    module=src,
                    file_path=f"{src} -> {dst}",
                    line=0,
                    symbol=sym_list[0] if sym_list else dst,
                    message=f"Sideways feature coupling between {src} and {dst} (layer {src_layer}): {preview}",
                )
            )

    return violations, edge_infos


def _check_python_graph(
    py_files: list[PythonFileIR],
    manifest: dict,
) -> tuple[list[Violation], list[EdgeInfo]]:
    py_layers: dict[str, int] = manifest["python_layers"]
    violations: list[Violation] = []
    edges_map: dict[tuple[str, str], set[str]] = defaultdict(set)

    for py_file in py_files:
        for line in py_file.has_blind_except:
            violations.append(
                Violation(
                    rule="role_boundary",
                    severity="error",
                    module=f"server/{py_file.module}",
                    file_path=py_file.path,
                    line=line,
                    symbol="except Exception",
                    message="Blind except Exception without reraise in live Python server",
                )
            )
        for imp in py_file.imports:
            if imp in py_layers and imp != py_file.module:
                edges_map[(py_file.module, imp)].add(imp)

    edge_infos: list[EdgeInfo] = []
    for (src, dst), syms in sorted(edges_map.items()):
        is_cycle = (dst, src) in edges_map
        is_upward = py_layers[src] < py_layers[dst]
        edge_infos.append(
            EdgeInfo(
                source=f"server/{src}",
                target=f"server/{dst}",
                symbols=sorted(syms),
                is_cycle=is_cycle,
                is_upward=is_upward,
            )
        )
        if is_upward:
            violations.append(
                Violation(
                    rule="topology",
                    severity="error",
                    module=f"server/{src}",
                    file_path=f"server/{src} -> server/{dst}",
                    line=0,
                    symbol=dst,
                    message=f"Python server upward import from layer {py_layers[src]} ({src}) to layer {py_layers[dst]} ({dst})",
                )
            )

    return violations, edge_infos


def _check_engine_purity(files: list[SwiftFileIR], manifest: dict) -> list[Violation]:
    reusable = set(manifest["reusable_modules"])
    forbidden = set(manifest["reed_domain_symbols"])
    violations: list[Violation] = []

    for file_ir in files:
        if file_ir.module not in reusable:
            continue
        leaks = sorted(file_ir.type_refs & forbidden)
        for sym in leaks:
            violations.append(
                Violation(
                    rule="topology",
                    severity="error",
                    module=file_ir.module,
                    file_path=file_ir.path,
                    line=1,
                    symbol=sym,
                    message=f"Reusable 4L module {file_ir.module} references REED domain symbol {sym}",
                )
            )
    return violations


def _strip_literals_and_comments(line: str) -> str:
    return SINGLE_STR_RE.sub('""', COMMENT_RE.sub("", line))


def _check_boundaries_and_levels(files: list[SwiftFileIR], manifest: dict) -> list[Violation]:
    boundary_apis: dict[str, list[str]] = manifest["boundary_apis"]
    strict_targets: dict[str, list[str]] = manifest["strict_adapter_targets"]
    print_allowed = set(manifest.get("print_allowed_files", []))
    pure_cfg = manifest["pure_leaf_indicators"]
    reducer_suffixes = tuple(pure_cfg["reducer_funcs"])
    forbidden_pure = set(pure_cfg["forbidden_calls_in_pure"])
    violations: list[Violation] = []

    for file_ir in files:
        fname = file_ir.path.split("/")[-1]
        all_tokens = file_ir.calls | file_ir.type_refs

        for line_no, raw_line in enumerate(file_ir.raw_lines, 1):
            cleaned = _strip_literals_and_comments(raw_line)
            if URL_SESSION_SHARED_RE.search(cleaned):
                violations.append(
                    Violation(
                        rule="role_boundary",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol="URLSession.shared",
                        message="Unbounded URLSession.shared is forbidden; configure a bounded URLSession with explicit timeouts",
                    )
                )
            if fname not in print_allowed and STDOUT_PRINT_RE.search(cleaned):
                violations.append(
                    Violation(
                        rule="role_boundary",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol="print(",
                        message="Raw stdout print() is forbidden in production code; use structured OSLog or diagnostics",
                    )
                )

        for category, allowed_files in strict_targets.items():
            if fname in allowed_files:
                continue
            api_set = set(boundary_apis.get(category, []))
            hits = sorted(all_tokens & api_set)
            if hits:
                violations.append(
                    Violation(
                        rule="role_boundary",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=1,
                        symbol=hits[0],
                        message=f"Raw {category} API ({', '.join(hits)}) used outside its declared adapter boundary",
                    )
                )

        for tdecl in file_ir.types:
            if tdecl.is_top_level and tdecl.role == "Unclassified":
                violations.append(
                    Violation(
                        rule="role_boundary",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=tdecl.line,
                        symbol=tdecl.name,
                        message=f"Top-level type {tdecl.name} has no architectural role; every type must belong to an explicit slot",
                    )
                )
            t_tokens = tdecl.calls | tdecl.type_refs
            touched_categories = [
                cat
                for cat, apis in boundary_apis.items()
                if cat in ("posix_fs", "file_coordination", "network", "keychain", "webview", "image_io", "background_task")
                and (t_tokens & set(apis))
            ]
            if len(touched_categories) >= 2 and tdecl.role != "Adapter":
                violations.append(
                    Violation(
                        rule="role_boundary",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=tdecl.line,
                        symbol=tdecl.name,
                        message=f"Mixed-role monolith {tdecl.name} combines orchestration with multiple raw OS channels ({', '.join(touched_categories)})",
                    )
                )

            if tdecl.role == "View":
                for cat in ("posix_fs", "file_coordination", "keychain", "network"):
                    hits = sorted(t_tokens & set(boundary_apis[cat]))
                    if hits:
                        violations.append(
                            Violation(
                                rule="role_boundary",
                                severity="error",
                                module=file_ir.module,
                                file_path=file_ir.path,
                                line=tdecl.line,
                                symbol=f"{tdecl.name}.{hits[0]}",
                                message=f"View {tdecl.name} touches raw {cat} API ({', '.join(hits)}) directly",
                            )
                        )

            if is_pure_reducer_or_selector(tdecl):
                bad = sorted(t_tokens & forbidden_pure)
                if bad:
                    violations.append(
                        Violation(
                            rule="role_boundary",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=tdecl.line,
                            symbol=tdecl.name,
                            message=f"Pure {tdecl.name} calls non-pure system API ({', '.join(bad)})",
                        )
                    )

            for method in tdecl.methods:
                m_tokens = method.calls | method.type_refs
                if any(method.name.startswith(s) or method.name.split("(")[0].endswith(s) for s in reducer_suffixes):
                    bad = sorted(m_tokens & forbidden_pure)
                    if bad:
                        violations.append(
                            Violation(
                                rule="role_boundary",
                                severity="error",
                                module=file_ir.module,
                                file_path=file_ir.path,
                                line=method.line,
                                symbol=f"{tdecl.name}.{method.name}",
                                message=f"Reducer function {tdecl.name}.{method.name} calls non-pure API ({', '.join(bad)})",
                            )
                        )

        for fdecl in file_ir.free_funcs:
            if any(fdecl.name.split("(")[0].endswith(s) for s in reducer_suffixes):
                bad = sorted((fdecl.calls | fdecl.type_refs) & forbidden_pure)
                if bad:
                    violations.append(
                        Violation(
                            rule="role_boundary",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=fdecl.line,
                            symbol=fdecl.name,
                            message=f"Pure reducer {fdecl.name} calls non-pure API ({', '.join(bad)})",
                        )
                    )

    return violations


def _check_unified_primitives(files: list[SwiftFileIR]) -> list[Violation]:
    violations: list[Violation] = []

    for file_ir in files:
        for tdecl in file_ir.types:
            if tdecl.name.startswith("Reusable"):
                violations.append(
                    Violation(
                        rule="state_primitives",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=tdecl.line,
                        symbol=tdecl.name,
                        message=f"Redundant 'Reusable' prefix in {tdecl.name}; name the primitive by what it is",
                    )
                )

        for line_no, raw_line in enumerate(file_ir.raw_lines, 1):
            if file_ir.module != "CorePrimitives" and MANUAL_EPOCH_RE.search(raw_line):
                violations.append(
                    Violation(
                        rule="state_primitives",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol=raw_line.strip(),
                        message="Ad-hoc manual generation/request counter; reuse CorePrimitives.EpochFence / LatestOnly",
                    )
                )
            if IS_LOADING_PROP_RE.search(raw_line):
                violations.append(
                    Violation(
                        rule="state_primitives",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol=raw_line.strip(),
                        message="Stored async boolean flag; represent waiting states as an explicit phase enum",
                    )
                )
            cleaned = _strip_literals_and_comments(raw_line)
            if LEGACY_TIMER_RE.search(cleaned):
                violations.append(
                    Violation(
                        rule="state_primitives",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol="Timer",
                        message="Legacy Foundation Timer is forbidden; use CorePrimitives.LatestTask or Task.sleep",
                    )
                )
            if FORCE_UNSAFE_RE.search(cleaned):
                violations.append(
                    Violation(
                        rule="state_primitives",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol=raw_line.strip(),
                        message="Force try!/as! is forbidden in production code; handle failures through typed states",
                    )
                )

        if file_ir.module != "CorePrimitives" and file_ir.raw_lines:
            joined = "\n".join(file_ir.raw_lines)
            for match in MANUAL_TASK_REPLACE_RE.finditer(joined):
                line_no = joined[: match.start()].count("\n") + 1
                violations.append(
                    Violation(
                        rule="state_primitives",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol=match.group(1),
                        message="Manual cancel-and-replace Task pattern; reuse CorePrimitives.LatestTask or SwiftUI .task(id:)",
                    )
                )

    return violations


def _check_swiftui_hot_paths(files: list[SwiftFileIR], manifest: dict) -> list[Violation]:
    scroll_items = set(manifest["scroll_item_files"])
    violations: list[Violation] = []

    for file_ir in files:
        fname = file_ir.path.split("/")[-1]
        is_scroll_item = fname in scroll_items

        for line_no, raw_line in enumerate(file_ir.raw_lines, 1):
            if "AnyView(" in raw_line or ": AnyView" in raw_line:
                violations.append(
                    Violation(
                        rule="render_value",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol="AnyView",
                        message="AnyView destroys SwiftUI structural identity and forces subtree rebuilds",
                    )
                )
            if FOREACH_ENUMERATED_RE.search(raw_line):
                violations.append(
                    Violation(
                        rule="render_value",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol="ForEach(.enumerated())",
                        message="ForEach over .enumerated() allocates on every view evaluation",
                    )
                )
            if is_scroll_item and "GeometryReader" in raw_line:
                violations.append(
                    Violation(
                        rule="render_value",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol="GeometryReader",
                        message="GeometryReader inside scroll row triggers repeated layout passes during scroll",
                    )
                )
            if RAW_APP_STORAGE_RE.search(raw_line):
                violations.append(
                    Violation(
                        rule="render_value",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line_no,
                        symbol="@AppStorage",
                        message="Raw @AppStorage string literal; define a typed static storageKey constant",
                    )
                )

        for tdecl in file_ir.types:
            is_view = bool(set(tdecl.inherits) & VIEW_BASES)
            if is_view and file_ir.raw_lines:
                end = min(tdecl.end_line, len(file_ir.raw_lines))
                for idx in range(max(tdecl.line - 1, 0), end):
                    line_text = file_ir.raw_lines[idx]
                    if ".sorted" in line_text or "Dictionary(grouping:" in line_text:
                        violations.append(
                            Violation(
                                rule="render_value",
                                severity="error",
                                module=file_ir.module,
                                file_path=file_ir.path,
                                line=idx + 1,
                                symbol=tdecl.name,
                                message=f"Sorting or grouping inside SwiftUI View {tdecl.name}; move projection into a pure Selector",
                            )
                        )
            if tdecl.role != "View":
                continue
            if is_scroll_item and tdecl.kind == "struct":
                for prop in tdecl.properties:
                    if prop.is_stored and prop.is_closure and not prop.name.startswith("content"):
                        violations.append(
                            Violation(
                                rule="render_value",
                                severity="error",
                                module=file_ir.module,
                                file_path=file_ir.path,
                                line=prop.line,
                                symbol=f"{tdecl.name}.{prop.name}",
                                message="Stored closure property on scroll-item View prevents SwiftUI equality skipping; pass actions via coordinator/environment or value",
                            )
                        )
            t_tokens = tdecl.calls | tdecl.type_refs
            if "AsyncImage" in t_tokens:
                violations.append(
                    Violation(
                        rule="render_value",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=tdecl.line,
                        symbol=f"{tdecl.name}.AsyncImage",
                        message="AsyncImage bypasses bounded ImageFiles bitmap pipeline",
                    )
                )

    return violations


def _check_file_role_cohesion(files: list[SwiftFileIR], manifest: dict) -> list[Violation]:
    reducer_suffixes = tuple(manifest["pure_leaf_indicators"]["reducer_funcs"])
    violations: list[Violation] = []

    for file_ir in files:
        top_types = [t for t in file_ir.types if t.is_top_level]
        swiftui_views = [
            t for t in top_types
            if "View" in t.inherits or "ViewModifier" in t.inherits
        ]
        uikit_bridges = [
            t for t in top_types
            if any(
                base in (
                    "UIViewController",
                    "UICollectionViewCell",
                    "UITableViewCell",
                    "UIViewRepresentable",
                    "UIViewControllerRepresentable",
                )
                for base in t.inherits
            )
        ]
        observable_types = [
            t for t in top_types
            if "Observable" in t.attributes
        ]
        driver_classes = [
            t for t in top_types
            if t.kind == "class"
            and t.role == "Flow"
            and "UIViewController" not in t.inherits
            and "UICollectionViewCell" not in t.inherits
            and "UITableViewCell" not in t.inherits
            and "Observable" not in t.attributes
        ]
        adapters = [
            t for t in top_types
            if t.role == "Adapter" and t.access != "private"
        ]
        reducers = [
            f for f in file_ir.free_funcs
            if any(f.name.split("(")[0].endswith(s) for s in reducer_suffixes)
        ]

        pure_types = [
            t for t in top_types
            if is_pure_reducer_or_selector(t)
        ]

        if swiftui_views and uikit_bridges:
            names = ", ".join(t.name for t in uikit_bridges)
            violations.append(
                Violation(
                    rule="role_boundary",
                    severity="error",
                    module=file_ir.module,
                    file_path=file_ir.path,
                    line=uikit_bridges[0].line,
                    symbol=uikit_bridges[0].name,
                    message=f"File mixes SwiftUI View with UIKit controller/bridge ({names}); isolate UIKit bridge in its own file",
                )
            )

        if swiftui_views and reducers:
            names = ", ".join(f.name.split("(")[0] for f in reducers)
            violations.append(
                Violation(
                    rule="role_boundary",
                    severity="error",
                    module=file_ir.module,
                    file_path=file_ir.path,
                    line=reducers[0].line,
                    symbol=reducers[0].name,
                    message=f"File mixes SwiftUI View with pure reducer ({names}); keep pure state transitions separate from UI",
                )
            )

        if (reducers or pure_types) and adapters:
            names = ", ".join(t.name for t in adapters)
            violations.append(
                Violation(
                    rule="role_boundary",
                    severity="error",
                    module=file_ir.module,
                    file_path=file_ir.path,
                    line=adapters[0].line,
                    symbol=adapters[0].name,
                    message=f"File mixes pure Reducer/Selector with IO Adapter ({names}); keep pure logic separate from IO",
                )
            )

    return violations


def _check_node_contracts(files: list[SwiftFileIR]) -> list[Violation]:
    violations: list[Violation] = []

    for file_ir in files:
        for tdecl in file_ir.types:
            if (set(tdecl.inherits) & VIEW_BASES) and file_ir.raw_lines:
                end = min(tdecl.end_line, len(file_ir.raw_lines))
                for idx in range(max(tdecl.line - 1, 0), end):
                    if VIEW_TASK_RE.search(file_ir.raw_lines[idx]):
                        violations.append(
                            Violation(
                                rule="node_contract",
                                severity="error",
                                module=file_ir.module,
                                file_path=file_ir.path,
                                line=idx + 1,
                                symbol=tdecl.name,
                                message=f"Imperative Task {{ }} inside SwiftUI View {tdecl.name}; dispatch via coordinator send/apply or .task(id:)/LatestTask",
                            )
                        )

            if "Observable" in tdecl.attributes and len(tdecl.methods) >= 6:
                method_bases = {m.name.split("(")[0] for m in tdecl.methods}
                if not (method_bases & {"send", "apply"}):
                    violations.append(
                        Violation(
                            rule="node_contract",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=tdecl.line,
                            symbol=tdecl.name,
                            message=f"Multi-method @Observable coordinator {tdecl.name} lacks a unified send/apply entry point",
                        )
                    )

    return violations


def _max_brace_depth(lines: list[str]) -> int:
    text = "\n".join(lines)
    text = TRIPLE_STR_RE.sub('""', text)
    text = COMMENT_RE.sub("", text)
    text = SINGLE_STR_RE.sub('""', text)
    depth = 0
    peak = 0
    for ch in text:
        if ch == "{":
            depth += 1
            if depth > peak:
                peak = depth
        elif ch == "}":
            depth = max(0, depth - 1)
    return peak


def _check_capability_matrix(files: list[SwiftFileIR], manifest: dict) -> list[Violation]:
    violations: list[Violation] = []
    protocol_names: set[str] = {
        tdecl.name
        for f in files
        for tdecl in f.types
        if tdecl.is_top_level and tdecl.kind == "protocol"
    }

    for file_ir in files:
        raw = file_ir.raw_lines
        for gvar in file_ir.global_vars:
            if not gvar.is_let:
                violations.append(
                    Violation(
                        rule="capability_matrix",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=gvar.line,
                        symbol=gvar.name,
                        message=f"Global mutable var '{gvar.name}' is forbidden; move state into an explicit Store or Reducer",
                    )
                )

        roles_in_file: dict[str, int] = {}
        for tdecl in file_ir.types:
            if tdecl.is_top_level:
                roles_in_file.setdefault(tdecl.role, tdecl.line)
        for ext in file_ir.extensions:
            if ext.resolved_role != "External":
                roles_in_file.setdefault(ext.resolved_role, ext.line)
        role_names = sorted(roles_in_file.keys())
        for idx, role_a in enumerate(role_names):
            for role_b in role_names[idx + 1 :]:
                if is_forbidden_role_pair(role_a, role_b):
                    violations.append(
                        Violation(
                            rule="role_boundary",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=min(roles_in_file[role_a], roles_in_file[role_b]),
                            symbol=f"{role_a}+{role_b}",
                            message=f"File mixes forbidden role combination ({role_a} + {role_b}); separate into distinct files",
                        )
                    )

        def check_owner(
            role: str,
            owner_name: str,
            line: int,
            attrs: list[str],
            props: list,
            methods: list,
            *,
            is_protocol: bool = False,
            forbid_nondeterminism: bool = False,
        ) -> None:
            caps = CAPABILITY_MATRIX.get(role)
            if not caps:
                return
            if "Observable" in attrs and caps["observable_attr"] == "FORB":
                violations.append(
                    Violation(
                        rule="capability_matrix",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=line,
                        symbol=owner_name,
                        message=f"@Observable is forbidden on {role} {owner_name} (Flow-only)",
                    )
                )
            for prop in props:
                if prop.is_static and not prop.is_let and prop.is_stored:
                    violations.append(
                        Violation(
                            rule="capability_matrix",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=prop.line,
                            symbol=f"{owner_name}.{prop.name}",
                            message=f"Mutable static var {owner_name}.{prop.name} is forbidden; encapsulate state in an instance or lock box",
                        )
                    )
                if (set(prop.attributes) & SWIFTUI_PROPERTY_ATTRS) and caps["swiftui_property"] == "FORB":
                    violations.append(
                        Violation(
                            rule="capability_matrix",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=prop.line,
                            symbol=f"{owner_name}.{prop.name}",
                            message=f"SwiftUI property wrapper on {role} {owner_name}.{prop.name} is forbidden (View-only)",
                        )
                    )
            for method in methods:
                if not is_protocol and method.has_async and caps["async_func"] == "FORB":
                    violations.append(
                        Violation(
                            rule="capability_matrix",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=method.line,
                            symbol=f"{owner_name}.{method.name}",
                            message=f"async method {owner_name}.{method.name} is forbidden on {role}",
                        )
                    )
                if raw and method.line > 0 and method.end_line >= method.line:
                    full_text = "\n".join(raw[method.line - 1 : method.end_line])
                    brace_pos = full_text.find("{")
                    body_text = full_text[brace_pos:] if brace_pos != -1 else ""
                    if caps["unstructured_task"] == "FORB" and TASK_SPAWN_RE.search(body_text):
                        violations.append(
                            Violation(
                                rule="capability_matrix",
                                severity="error",
                                module=file_ir.module,
                                file_path=file_ir.path,
                                line=method.line,
                                symbol=f"{owner_name}.{method.name}",
                                message=f"Task {{ }} inside {role} {owner_name}.{method.name} is forbidden",
                            )
                        )
                    if forbid_nondeterminism:
                        nd_match = NONDETERMINISM_RE.search(body_text)
                        if nd_match:
                            violations.append(
                                Violation(
                                    rule="capability_matrix",
                                    severity="error",
                                    module=file_ir.module,
                                    file_path=file_ir.path,
                                    line=method.line,
                                    symbol=f"{owner_name}.{method.name}",
                                    message=f"Nondeterministic call '{nd_match.group(0)}' forbidden inside pure {owner_name}.{method.name}",
                                )
                            )

        for tdecl in file_ir.types:
            check_owner(
                tdecl.role,
                tdecl.name,
                tdecl.line,
                tdecl.attributes,
                tdecl.properties,
                tdecl.methods,
                is_protocol=(tdecl.kind == "protocol"),
                forbid_nondeterminism=is_pure_reducer_or_selector(tdecl),
            )
        for ext in file_ir.extensions:
            if ext.resolved_role != "External":
                ext_is_reducer = "FeatureReducer" in ext.inherits or "ThrowingFeatureReducer" in ext.inherits
                ext_is_protocol = ext.target_name.split(".")[0] in protocol_names
                check_owner(
                    ext.resolved_role,
                    f"ext({ext.target_name})",
                    ext.line,
                    [],
                    ext.properties,
                    ext.methods,
                    is_protocol=ext_is_protocol,
                    forbid_nondeterminism=ext_is_reducer,
                )

        for fn in file_ir.free_funcs:
            if fn.has_async:
                violations.append(
                    Violation(
                        rule="capability_matrix",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=fn.line,
                        symbol=fn.name,
                        message=f"Free async func {fn.name} is forbidden; place inside an Adapter or Flow",
                    )
                )

    return violations


DELEGATE_BASES: frozenset[str] = frozenset(
    {
        "NSObject",
        "WKScriptMessageHandler",
        "WKNavigationDelegate",
        "AVAudioPlayerDelegate",
        "URLSessionTaskDelegate",
        "UICollectionViewDelegate",
        "UIScrollViewDelegate",
    }
)
UPWARD_MUTATE_CLOSURE_RE = re.compile(
    r":\s*(?:@escaping\s+)?(?:@MainActor\s+)?(?:@Sendable\s+)?"
    r"(?:LibraryImporter\.Write|\bWrite\b|\(\s*(?:LibrarySnapshot|ReadingProgress)\s*\)\s*(?:async\s*)?(?:throws\s*)?->\s*(?:LibrarySnapshot|ReadingProgress))"
)


def _check_data_flow(files: list[SwiftFileIR]) -> list[Violation]:
    violations: list[Violation] = []
    for file_ir in files:
        for tdecl in file_ir.types:
            if tdecl.role != "View" and not (set(tdecl.inherits) & DELEGATE_BASES):
                stored = [p for p in tdecl.properties if p.is_stored and not p.is_static]
                closures = [p for p in stored if p.is_closure]
                if tdecl.kind == "struct" and len(closures) >= 2:
                    names = ", ".join(p.name for p in closures)
                    violations.append(
                        Violation(
                            rule="data_flow",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=tdecl.line,
                            symbol=tdecl.name,
                            message=f"Callback bag struct {tdecl.name} stores {len(closures)} closures ({names}); pass plain data down and return results up",
                        )
                    )
                elif tdecl.kind == "class" and len(closures) >= 2 and len(closures) * 2 >= len(stored):
                    names = ", ".join(p.name for p in closures)
                    violations.append(
                        Violation(
                            rule="data_flow",
                            severity="error",
                            module=file_ir.module,
                            file_path=file_ir.path,
                            line=tdecl.line,
                            symbol=tdecl.name,
                            message=f"Callback bag class {tdecl.name} stores {len(closures)}/{len(stored)} closure fields ({names}); replace closure indirection with direct data/protocol flow",
                        )
                    )

            if file_ir.module in ("Sync", "REEDCore") or tdecl.role in ("Adapter", "Pure"):
                for method in tdecl.methods:
                    if UPWARD_MUTATE_CLOSURE_RE.search(method.signature_text):
                        violations.append(
                            Violation(
                                rule="data_flow",
                                severity="error",
                                module=file_ir.module,
                                file_path=file_ir.path,
                                line=method.line,
                                symbol=f"{tdecl.name}.{method.name}",
                                message=f"Lower-layer {tdecl.name}.{method.name} accepts an upward state-mutating closure; return plain data and let the owning store apply it",
                            )
                        )
    return violations


def _check_catch_abstraction(
    slice_lines: list[str],
    start_line: int,
    symbol: str,
    file_ir: SwiftFileIR,
) -> list[Violation]:
    violations: list[Violation] = []
    idx = 0
    total = len(slice_lines)
    while idx < total:
        stripped = slice_lines[idx].strip()
        if stripped.startswith(("catch", "} catch")) and "{" in stripped:
            catch_start = idx
            after_catch = stripped.split("catch", 1)[1]
            depth = after_catch.count("{") - after_catch.count("}")
            idx += 1
            body_lines: list[str] = []
            while idx < total and depth > 0:
                cur = slice_lines[idx]
                depth += cur.count("{") - cur.count("}")
                if depth > 0:
                    body_lines.append(cur)
                idx += 1
            has_await = any("await " in line for line in body_lines)
            mechanics = sum(
                1
                for line in body_lines
                if classify_statement(line) in {"BIND", "MUTATE"}
            )
            if has_await and mechanics >= BUDGETS.max_catch_mechanics_lines:
                violations.append(
                    Violation(
                        rule="function_grammar",
                        severity="error",
                        module=file_ir.module,
                        file_path=file_ir.path,
                        line=start_line + catch_start,
                        symbol=symbol,
                        message=(
                            f"Error branch in {symbol} mixes async orchestration with {mechanics} inline "
                            f"state/calculation bindings (>= {BUDGETS.max_catch_mechanics_lines}); "
                            "extract the retry/recovery policy into a dedicated step"
                        ),
                    )
                )
        else:
            idx += 1
    return violations


def _check_function_grammar(
    files: list[SwiftFileIR],
    max_depth: int = BUDGETS.max_brace_depth,
) -> tuple[list[Violation], int]:
    violations: list[Violation] = []
    statements_classified = 0

    def inspect_func(symbol: str, start_line: int, end_line: int, file_ir: SwiftFileIR) -> None:
        nonlocal statements_classified
        if end_line < start_line:
            return
        slice_lines = file_ir.raw_lines[start_line - 1 : end_line]
        for line in slice_lines:
            if classify_statement(line) != "STRUCT":
                statements_classified += 1
        depth = _max_brace_depth(slice_lines)
        if depth > max_depth:
            violations.append(
                Violation(
                    rule="function_grammar",
                    severity="error",
                    module=file_ir.module,
                    file_path=file_ir.path,
                    line=start_line,
                    symbol=symbol,
                    message=f"Function {symbol} exceeds maximum brace depth ({depth} > {max_depth}); flatten into orchestrator + pure leaves",
                )
            )
        violations.extend(_check_catch_abstraction(slice_lines, start_line, symbol, file_ir))

    for file_ir in files:
        if not file_ir.raw_lines:
            continue
        for tdecl in file_ir.types:
            for method in tdecl.methods:
                inspect_func(f"{tdecl.name}.{method.name}", method.line, method.end_line, file_ir)
        for ext in file_ir.extensions:
            for method in ext.methods:
                inspect_func(f"ext({ext.target_name}).{method.name}", method.line, method.end_line, file_ir)
        for fn in file_ir.free_funcs:
            inspect_func(fn.name, fn.line, fn.end_line, file_ir)

    return violations, statements_classified


ENTRY_PROTOCOLS: frozenset[str] = frozenset(
    {
        "App",
        "Widget",
        "WidgetBundle",
        "AppIntent",
        "AppShortcutsProvider",
        "NSApplicationDelegate",
        "UIApplicationDelegate",
    }
)


def _check_reachability(
    files: list[SwiftFileIR],
    manifest: dict,
) -> tuple[list[Violation], dict[str, int]]:
    reusable = set(manifest.get("reusable_modules", []))
    all_types: dict[str, list[tuple[SwiftFileIR, TypeDecl]]] = defaultdict(list)
    for f in files:
        for t in f.types:
            if t.is_top_level:
                all_types[t.name].append((f, t))

    roots: set[str] = set()
    for f in files:
        for t in f.types:
            if not t.is_top_level:
                continue
            if "main" in t.attributes or any(c in ENTRY_PROTOCOLS for c in t.inherits):
                roots.add(t.name)
            elif f.module == "Share" and "UIViewController" in t.inherits:
                roots.add(t.name)

    if not roots:
        return [], {"reachable_types": len(all_types), "unreachable_types": 0}

    type_names = set(all_types.keys())
    ident_re = re.compile(r"\b[A-Z][A-Za-z0-9_]*\b")
    call_re = re.compile(r"\b([a-z_][A-Za-z0-9_]*)\s*\(")

    # Unified graph over both type nodes ("T:Name") and free-func nodes ("F:name")
    adj: dict[str, set[str]] = defaultdict(set)
    free_names: set[str] = set()
    for f in files:
        for fn in f.free_funcs:
            free_names.add(fn.name.split("(")[0])

    ext_member_refs: dict[str, set[str]] = defaultdict(set)
    for f in files:
        for ext in f.extensions:
            if ext.target_name not in type_names:
                ext_body = "\n".join(f.raw_lines[ext.line - 1 : ext.end_line])
                ext_refs = {f"T:{tok}" for tok in ident_re.findall(ext_body) if tok in type_names}
                ext_refs |= {f"F:{m.group(1)}" for m in call_re.finditer(ext_body) if m.group(1) in free_names}
                for m in ext.methods:
                    ext_member_refs[m.name.split("(")[0]].update(ext_refs)
                for p in ext.properties:
                    ext_member_refs[p.name].update(ext_refs)

    def link_body(node_key: str, body: str, own_type: str | None = None) -> None:
        for tok in set(ident_re.findall(body)):
            if tok in type_names and tok != own_type:
                adj[node_key].add(f"T:{tok}")
        for m in call_re.finditer(body):
            cname = m.group(1)
            if cname in free_names:
                adj[node_key].add(f"F:{cname}")
            if cname in ext_member_refs:
                adj[node_key].update(ext_member_refs[cname])
        for prop_name, targets in ext_member_refs.items():
            if f".{prop_name}" in body:
                adj[node_key].update(targets)

    for f in files:
        for t in f.types:
            if not t.is_top_level:
                continue
            node = f"T:{t.name}"
            body = "\n".join(f.raw_lines[t.line - 1 : t.end_line])
            link_body(node, body, own_type=t.name)
            for inh in t.inherits:
                if inh in type_names and inh != t.name:
                    adj[node].add(f"T:{inh}")
        for ext in f.extensions:
            if ext.target_name in type_names:
                node = f"T:{ext.target_name}"
                body = "\n".join(f.raw_lines[ext.line - 1 : ext.end_line])
                link_body(node, body, own_type=ext.target_name)
                for inh in ext.inherits:
                    if inh in type_names and inh != ext.target_name:
                        adj[node].add(f"T:{inh}")
        for fn in f.free_funcs:
            fname = fn.name.split("(")[0]
            body = "\n".join(f.raw_lines[fn.line - 1 : fn.end_line])
            link_body(f"F:{fname}", body)

    seen: set[str] = {f"T:{r}" for r in roots}
    queue = deque(seen)
    while queue:
        cur = queue.popleft()
        for nxt in adj.get(cur, ()):
            if nxt not in seen:
                seen.add(nxt)
                queue.append(nxt)

    violations: list[Violation] = []
    unreachable_app = 0
    for name in sorted(type_names):
        if f"T:{name}" in seen:
            continue
        for f, t in all_types[name]:
            if f.module in reusable:
                continue
            unreachable_app += 1
            violations.append(
                Violation(
                    rule="reachability",
                    severity="error",
                    module=f.module,
                    file_path=f.path,
                    line=t.line,
                    symbol=name,
                    message=f"{t.role} {name} is unreachable from any live app/extension/server entry point (dead code)",
                )
            )

    reachable_types = sum(1 for name in type_names if f"T:{name}" in seen)
    return violations, {
        "reachable_types": reachable_types,
        "unreachable_types": unreachable_app,
    }


def run_audit(
    swift_files: list[SwiftFileIR],
    python_files: list[PythonFileIR],
    manifest: dict,
) -> AuditResult:
    swift_edges_map, _ = _build_swift_graph(swift_files)
    v_graph, swift_edges = _check_swift_graph(swift_edges_map, manifest)
    v_py, py_edges = _check_python_graph(python_files, manifest)
    v_purity = _check_engine_purity(swift_files, manifest)
    v_bounds = _check_boundaries_and_levels(swift_files, manifest)
    v_matrix = _check_capability_matrix(swift_files, manifest)
    v_nodes = _check_node_contracts(swift_files)
    v_unify = _check_unified_primitives(swift_files)
    v_hot = _check_swiftui_hot_paths(swift_files, manifest)
    v_cohesion = _check_file_role_cohesion(swift_files, manifest)
    v_data_flow = _check_data_flow(swift_files)
    v_grammar, statements_classified = _check_function_grammar(swift_files)
    v_reach, reach_stats = _check_reachability(swift_files, manifest)

    module_roles: dict[str, dict[str, int]] = defaultdict(lambda: defaultdict(int))
    for file_ir in swift_files:
        for tdecl in file_ir.types:
            module_roles[file_ir.module][tdecl.role] += 1

    coverage = {
        "swift_files": len(swift_files),
        "python_files": len(python_files),
        "top_level_types": sum(1 for f in swift_files for t in f.types if t.is_top_level),
        "extensions_resolved": sum(1 for f in swift_files for e in f.extensions if e.resolved_role != "External"),
        "methods_checked": sum(
            len(t.methods) for f in swift_files for t in f.types
        ) + sum(len(e.methods) for f in swift_files for e in f.extensions),
        "free_funcs_checked": sum(len(f.free_funcs) for f in swift_files),
        "properties_checked": sum(
            len(t.properties) for f in swift_files for t in f.types
        ) + sum(len(e.properties) for f in swift_files for e in f.extensions),
        "global_vars_checked": sum(len(f.global_vars) for f in swift_files),
        "statements_classified": statements_classified,
        "reachable_types": reach_stats["reachable_types"],
        "unreachable_types": reach_stats["unreachable_types"],
        "unclassified_types": sum(1 for f in swift_files for t in f.types if t.is_top_level and t.role == "Unclassified"),
    }

    all_violations = (
        v_graph
        + v_py
        + v_purity
        + v_bounds
        + v_matrix
        + v_nodes
        + v_unify
        + v_hot
        + v_cohesion
        + v_data_flow
        + v_grammar
        + v_reach
    )
    all_violations.sort(key=lambda v: (0 if v.severity == "error" else 1, v.rule, v.file_path, v.line))

    return AuditResult(
        violations=all_violations,
        swift_edges=swift_edges,
        python_edges=py_edges,
        module_roles={m: dict(r) for m, r in sorted(module_roles.items())},
        file_count=len(swift_files) + len(python_files),
        coverage=coverage,
    )
