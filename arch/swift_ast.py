"""Swift AST parser backed by Apple's `xcrun swiftc -swift-version 6 -parse-as-library -dump-parse`.

Turns Swift source files into a uniform intermediate representation of files,
modules, declarations, roles, type references, function calls, and SwiftUI
properties without external dependencies.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
import re
import subprocess


@dataclass
class PropertyDecl:
    name: str
    line: int
    type_text: str
    is_stored: bool
    is_closure: bool
    attributes: list[str] = field(default_factory=list)


@dataclass
class FuncDecl:
    name: str
    line: int
    end_line: int
    calls: set[str] = field(default_factory=set)
    dot_refs: set[str] = field(default_factory=set)
    type_refs: set[str] = field(default_factory=set)
    has_async: bool = False
    is_mutating: bool = False
    is_static: bool = False


@dataclass
class TypeDecl:
    kind: str
    name: str
    file_path: str
    module: str
    line: int
    end_line: int
    inherits: list[str] = field(default_factory=list)
    attributes: list[str] = field(default_factory=list)
    access: str = "internal"
    properties: list[PropertyDecl] = field(default_factory=list)
    methods: list[FuncDecl] = field(default_factory=list)
    calls: set[str] = field(default_factory=set)
    dot_refs: set[str] = field(default_factory=set)
    type_refs: set[str] = field(default_factory=set)
    role: str = "Unclassified"
    is_top_level: bool = True


@dataclass
class SwiftFileIR:
    path: str
    module: str
    imports: list[str] = field(default_factory=list)
    types: list[TypeDecl] = field(default_factory=list)
    free_funcs: list[FuncDecl] = field(default_factory=list)
    type_refs: set[str] = field(default_factory=set)
    calls: set[str] = field(default_factory=set)
    dot_refs: set[str] = field(default_factory=set)
    raw_lines: list[str] = field(default_factory=list)


TYPE_DECL_KINDS = {
    "struct_decl": "struct",
    "class_decl": "class",
    "enum_decl": "enum",
    "actor_decl": "actor",
    "protocol_decl": "protocol",
}

RANGE_RE = re.compile(r"range=\[[^:\]]+:(\d+):\d+\s*-\s*line:(\d+):\d+\]")
QUOTED_RE = re.compile(r'"((?:[^"\\]|\\.)*)"')
INHERITS_HEADER_RE = re.compile(r":\s*([^{]+?)(?:\s+where\b|\s*\{|$)")
MODULE_RE = re.compile(r'module="([^"]*)"')
ACCESS_RE = re.compile(r"access_level=(\w+)")
NAME_ATTR_RE = re.compile(r'name="([^"]*)"')
TYPE_IDENT_RE = re.compile(r'id="([A-Z][A-Za-z0-9_]*)"')
STRING_MASK_RE = re.compile(r'#+"(?:[^"]|"(?!#))*"#+|"(?:[^"\\]|\\.)*"')
COMMENT_MASK_RE = re.compile(r"//[^\n]*|/\*.*?\*/", re.DOTALL)
UPPER_IDENT_RE = re.compile(r"\b([A-Z][A-Za-z0-9_]*)\b")
CLOSURE_TYPE_RE = re.compile(r"->\s*\S|\(\s*\)\s*(?:async\s*)?(?:throws\s*)?->")


def module_for_swift_path(rel_path: str) -> str:
    parts = Path(rel_path).parts
    if len(parts) >= 2 and parts[0] == "Sources":
        return parts[1]
    if len(parts) >= 4 and parts[0] == "Packages" and parts[2] == "Sources":
        return parts[3]
    if len(parts) >= 3 and parts[0] == "App" and parts[1] == "REED":
        return parts[2] if len(parts) >= 4 else "App"
    if len(parts) >= 4 and parts[0] == "App" and parts[1] == "REEDServer" and parts[2] == "Sources":
        return parts[3]
    if len(parts) >= 2 and parts[0] == "App":
        return parts[1]
    return parts[0]


def discover_swift_files(root: Path, swift_roots: list[str]) -> list[str]:
    files: list[str] = []
    skip_parts = {".build", "Tests", "REEDTests", "REEDServerTests", "REEDDesignSystemTests", "Vendor"}
    for entry in swift_roots:
        base = root / entry
        if not base.exists():
            continue
        for path in sorted(base.rglob("*.swift")):
            if path.name == "Package.swift":
                continue
            rel = path.relative_to(root)
            if any(part in skip_parts for part in rel.parts):
                continue
            files.append(rel.as_posix())
    return files


def _strip_comments_and_strings(source: str) -> str:
    no_comments = COMMENT_MASK_RE.sub(" ", source)
    return STRING_MASK_RE.sub('""', no_comments)


def _line_range(header: str) -> tuple[int, int]:
    match = RANGE_RE.search(header)
    if not match:
        return 0, 0
    return int(match.group(1)), int(match.group(2))


def _decl_name(header: str) -> str:
    without_attrs = re.sub(r'\b\w+="[^"]*"', "", header)
    match = QUOTED_RE.search(without_attrs)
    return match.group(1) if match else ""


def _parse_single_file_ast(path: str, ast_lines: list[str], raw_text: str) -> SwiftFileIR:
    module = module_for_swift_path(path)
    raw_lines = raw_text.splitlines()
    file_ir = SwiftFileIR(path=path, module=module, raw_lines=raw_lines)

    clean_source = _strip_comments_and_strings(raw_text)
    file_ir.type_refs.update(UPPER_IDENT_RE.findall(clean_source))

    stack: list[tuple[int, str, object]] = []
    depth = 0

    for line in ast_lines:
        stripped = line.lstrip()
        if not stripped.startswith("("):
            depth += line.count("(") - line.count(")")
            while stack and depth < stack[-1][0]:
                stack.pop()
            continue

        node_depth = depth
        tag_end = 1
        while tag_end < len(stripped) and (stripped[tag_end].isalnum() or stripped[tag_end] == "_"):
            tag_end += 1
        tag = stripped[1:tag_end]

        active_type = next((obj for _, kind, obj in reversed(stack) if kind == "type"), None)
        active_func = next((obj for _, kind, obj in reversed(stack) if kind == "func"), None)

        if tag == "import_decl":
            mod_match = MODULE_RE.search(stripped)
            if mod_match:
                file_ir.imports.append(mod_match.group(1))

        elif tag == "extension_decl":
            stack.append((node_depth, "extension", None))

        elif tag in TYPE_DECL_KINDS:
            start_line, end_line = _line_range(stripped)
            name = _decl_name(stripped)
            inherits: list[str] = []
            if start_line > 0 and start_line <= len(raw_lines):
                header_slice = " ".join(
                    raw_lines[start_line - 1 : min(len(raw_lines), start_line + 4)]
                )
                brace_pos = header_slice.find("{")
                if brace_pos != -1:
                    header_slice = header_slice[:brace_pos]
                header_no_generics = re.sub(r"<[^>]*>", "", header_slice)
                inh_match = INHERITS_HEADER_RE.search(header_no_generics)
                if inh_match:
                    raw_inh = inh_match.group(1)
                    for item in raw_inh.split(","):
                        cleaned = item.strip().lstrip("@preconcurrency ").strip()
                        if cleaned:
                            inherits.append(cleaned)
            in_extension = any(kind == "extension" for _, kind, _ in stack)
            tdecl = TypeDecl(
                kind=TYPE_DECL_KINDS[tag],
                name=name,
                file_path=path,
                module=module,
                line=start_line,
                end_line=end_line,
                inherits=inherits,
                is_top_level=(active_type is None and not in_extension),
            )
            if start_line > 0 and start_line <= len(raw_lines):
                header_window = "\n".join(raw_lines[max(0, start_line - 3):start_line])
                tdecl.attributes = re.findall(r"@([A-Za-z_][A-Za-z0-9_]*)", header_window)
            if name:
                file_ir.types.append(tdecl)
                stack.append((node_depth, "type", tdecl))

        elif tag == "access_control_attr" and active_type is not None and active_func is None:
            type_entry = next(((d, obj) for d, kind, obj in reversed(stack) if kind == "type"), None)
            if type_entry is not None and node_depth == type_entry[0] + 1 and isinstance(active_type, TypeDecl):
                acc = ACCESS_RE.search(stripped)
                if acc and active_type.access == "internal":
                    active_type.access = acc.group(1)

        elif tag == "func_decl":
            start_line, end_line = _line_range(stripped)
            name = _decl_name(stripped)
            fdecl = FuncDecl(name=name, line=start_line, end_line=end_line)
            if start_line > 0 and start_line <= len(raw_lines):
                sig = raw_lines[start_line - 1]
                fdecl.has_async = " async" in sig
                fdecl.is_mutating = "mutating " in sig
                fdecl.is_static = "static " in sig
            if isinstance(active_type, TypeDecl):
                active_type.methods.append(fdecl)
            else:
                file_ir.free_funcs.append(fdecl)
            stack.append((node_depth, "func", fdecl))

        elif tag == "var_decl" and isinstance(active_type, TypeDecl) and active_func is None:
            start_line, _ = _line_range(stripped)
            name = _decl_name(stripped)
            if name and start_line > 0 and start_line <= len(raw_lines):
                src_line = raw_lines[start_line - 1].strip()
                is_stored = "{" not in src_line or "didSet" in src_line or "willSet" in src_line or "=" in src_line.split("{")[0]
                is_closure = bool(CLOSURE_TYPE_RE.search(src_line)) and ("let " in src_line or "var " in src_line)
                attrs = re.findall(r"@([A-Za-z_][A-Za-z0-9_]*)", src_line)
                active_type.properties.append(
                    PropertyDecl(
                        name=name,
                        line=start_line,
                        type_text=src_line,
                        is_stored=is_stored,
                        is_closure=is_closure,
                        attributes=attrs,
                    )
                )

        elif tag == "unresolved_decl_ref_expr":
            m = NAME_ATTR_RE.search(stripped)
            if m:
                sym = m.group(1)
                file_ir.calls.add(sym)
                if isinstance(active_type, TypeDecl):
                    active_type.calls.add(sym)
                if isinstance(active_func, FuncDecl):
                    active_func.calls.add(sym)

        elif tag == "unresolved_dot_expr":
            m = NAME_ATTR_RE.search(stripped)
            if m:
                sym = m.group(1)
                file_ir.dot_refs.add(sym)
                if isinstance(active_type, TypeDecl):
                    active_type.dot_refs.add(sym)
                if isinstance(active_func, FuncDecl):
                    active_func.dot_refs.add(sym)

        for tid in TYPE_IDENT_RE.findall(stripped):
            file_ir.type_refs.add(tid)
            if isinstance(active_type, TypeDecl):
                active_type.type_refs.add(tid)
            if isinstance(active_func, FuncDecl):
                active_func.type_refs.add(tid)

        depth += line.count("(") - line.count(")")
        while stack and depth <= stack[-1][0]:
            stack.pop()

    for tdecl in file_ir.types:
        tdecl.role = classify_type_role(tdecl)

    return file_ir


def classify_type_role(tdecl: TypeDecl) -> str:
    inherits_set = set(tdecl.inherits)
    name = tdecl.name
    if tdecl.kind == "protocol":
        return "Contract"
    if "FeatureReducer" in inherits_set or "ThrowingFeatureReducer" in inherits_set:
        return "Reducer"
    if "View" in inherits_set or "ViewModifier" in inherits_set or "Layout" in inherits_set or "UIViewRepresentable" in inherits_set or "UIViewControllerRepresentable" in inherits_set or "Widget" in inherits_set or "App" in inherits_set:
        return "View"
    if any(name.endswith(suffix) for suffix in ("View", "Screen", "Bar", "Button", "Tile", "Row", "List", "Cell", "Overlay", "Controls", "Picker", "Popover", "Header", "Card", "Badge", "Stack", "Grid")):
        if tdecl.kind == "struct" or tdecl.kind == "class":
            return "View"
    if name.endswith("Action") or name.endswith("Event") or name.endswith("Change") or name.endswith("Command") or name.endswith("Intent"):
        return "Action"
    if name.endswith("State") or name.endswith("Phase") or name.endswith("Snapshot") or name.endswith("Mode") or name.endswith("Status") or name.endswith("Result") or name.endswith("Issue") or name.endswith("Error"):
        return "State"
    if name.endswith("Reducer"):
        return "Reducer"
    if name.endswith("Queries") or name.endswith("Selector") or name.endswith("Selectors") or name.endswith("Plan"):
        return "Selector"
    if name.endswith("Fence") or name.endswith("Pass") or name.endswith("Generation") or name.endswith("Debouncer") or name.endswith("SingleFlight") or name.endswith("RetryPolicy") or name.endswith("TimelineSync") or name.endswith("LatestOnly"):
        return "Effector"
    if name.endswith("Coordinator") or name.endswith("Model") or name.endswith("Importer") or name.endswith("Jobs") or name.endswith("Sync") or name.endswith("Player") or name.endswith("Controller"):
        return "Orchestrator"
    if name.endswith("Adapter") or name.endswith("Client") or name.endswith("Storage") or name.endswith("Store") or name.endswith("Scanner") or name.endswith("Cache") or name.endswith("Folder") or name.endswith("Files") or name.endswith("Link") or name.endswith("QueryBox") or name.endswith("Inbox"):
        return "Adapter"
    if tdecl.kind == "struct" or tdecl.kind == "enum":
        if not tdecl.methods:
            return "State"
        return "Algorithm"
    return "Orchestrator"


def parse_swift_files(root: Path, rel_paths: list[str]) -> list[SwiftFileIR]:
    if not rel_paths:
        return []
    cmd = ["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-dump-parse", *rel_paths]
    res = subprocess.run(cmd, cwd=root, capture_output=True, text=True)
    if res.returncode != 0:
        errors = [line for line in res.stderr.splitlines() if ": error:" in line][:10]
        raise RuntimeError("swiftc -dump-parse failed:\n" + "\n".join(errors))

    chunks: list[tuple[str, list[str]]] = []
    current_path: str | None = None
    current_lines: list[str] = []

    combined = res.stderr if res.stderr.strip() else res.stdout
    for line in combined.splitlines():
        if line.startswith('(source_file "'):
            if current_path is not None:
                chunks.append((current_path, current_lines))
            end_q = line.find('"', len('(source_file "'))
            current_path = line[len('(source_file "'):end_q]
            current_lines = [line]
        elif current_path is not None:
            current_lines.append(line)

    if current_path is not None:
        chunks.append((current_path, current_lines))

    results: list[SwiftFileIR] = []
    for path, ast_lines in chunks:
        full_path = root / path
        raw_text = full_path.read_text(encoding="utf-8") if full_path.exists() else ""
        results.append(_parse_single_file_ast(path, ast_lines, raw_text))
    return results
