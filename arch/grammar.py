"""Closed monolithic architectural grammar and capability matrix for Swift code.

Every top-level declaration, extension, member property, method, statement effect,
nondeterminism source, OS channel, and file composition is governed by ONE table
using default-DENY semantics.
"""

from __future__ import annotations

from dataclasses import dataclass
import re

ROLES: tuple[str, ...] = (
    "Contract",
    "Data",
    "Reducer",
    "Selector",
    "Algorithm",
    "Effector",
    "Adapter",
    "Orchestrator",
    "View",
)

CONSTRUCTS: tuple[str, ...] = (
    "protocol_decl",
    "value_decl",
    "reference_decl",
    "observable_attr",
    "reducer_protocol",
    "swiftui_property",
    "static_mutable_var",
    "async_func",
    "mutating_func",
    "unstructured_task",
    "nondeterminism",
    "os_channel",
    "unsafe_escape",
)

# REQ  = required signature element for the role
# OK   = permitted in this role
# FORB = forbidden in this role (compile-time arch error)
CAPABILITY_MATRIX: dict[str, dict[str, str]] = {
    "Contract": {
        "protocol_decl": "REQ",
        "value_decl": "FORB",
        "reference_decl": "FORB",
        "observable_attr": "FORB",
        "reducer_protocol": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "OK",
        "mutating_func": "OK",
        "unstructured_task": "FORB",
        "nondeterminism": "FORB",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "Data": {
        "protocol_decl": "FORB",
        "value_decl": "REQ",
        "reference_decl": "FORB",
        "observable_attr": "FORB",
        "reducer_protocol": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "FORB",
        "mutating_func": "OK",
        "unstructured_task": "FORB",
        "nondeterminism": "OK",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "Reducer": {
        "protocol_decl": "FORB",
        "value_decl": "REQ",
        "reference_decl": "FORB",
        "observable_attr": "FORB",
        "reducer_protocol": "REQ",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "FORB",
        "mutating_func": "OK",
        "unstructured_task": "FORB",
        "nondeterminism": "FORB",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "Selector": {
        "protocol_decl": "FORB",
        "value_decl": "REQ",
        "reference_decl": "FORB",
        "observable_attr": "FORB",
        "reducer_protocol": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "FORB",
        "mutating_func": "FORB",
        "unstructured_task": "FORB",
        "nondeterminism": "FORB",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "Algorithm": {
        "protocol_decl": "FORB",
        "value_decl": "OK",
        "reference_decl": "OK",
        "observable_attr": "FORB",
        "reducer_protocol": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "FORB",
        "mutating_func": "OK",
        "unstructured_task": "FORB",
        "nondeterminism": "FORB",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "Effector": {
        "protocol_decl": "FORB",
        "value_decl": "OK",
        "reference_decl": "OK",
        "observable_attr": "OK",
        "reducer_protocol": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "OK",
        "mutating_func": "OK",
        "unstructured_task": "OK",
        "nondeterminism": "OK",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "Adapter": {
        "protocol_decl": "FORB",
        "value_decl": "OK",
        "reference_decl": "OK",
        "observable_attr": "FORB",
        "reducer_protocol": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "OK",
        "mutating_func": "OK",
        "unstructured_task": "OK",
        "nondeterminism": "OK",
        "os_channel": "OK",
        "unsafe_escape": "FORB",
    },
    "Orchestrator": {
        "protocol_decl": "FORB",
        "value_decl": "OK",
        "reference_decl": "OK",
        "observable_attr": "OK",
        "reducer_protocol": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "OK",
        "mutating_func": "OK",
        "unstructured_task": "OK",
        "nondeterminism": "OK",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "View": {
        "protocol_decl": "FORB",
        "value_decl": "OK",
        "reference_decl": "OK",
        "observable_attr": "FORB",
        "reducer_protocol": "FORB",
        "swiftui_property": "OK",
        "static_mutable_var": "FORB",
        "async_func": "FORB",
        "mutating_func": "FORB",
        "unstructured_task": "FORB",
        "nondeterminism": "OK",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
}

# IO Channel Families: an Adapter may touch at most ONE IO family.
# `dispatch_queue` is an internal synchronization primitive allowed in adapters,
# not an independent external IO family.
CHANNEL_FAMILIES: dict[str, str] = {
    "posix_fs": "filesystem",
    "file_manager": "filesystem",
    "file_coordination": "filesystem",
    "network": "network",
    "keychain": "keychain",
    "defaults": "defaults",
    "notification_center": "notifications",
    "webview": "webview",
    "audio_video": "media",
    "background_task": "background",
    "image_io": "imaging",
    "process": "process",
    "sqlite": "database",
    "workspace_pasteboard": "desktop_ui",
}

SWIFTUI_PROPERTY_ATTRS: frozenset[str] = frozenset(
    {
        "State",
        "Binding",
        "Environment",
        "AppStorage",
        "SceneStorage",
        "FocusState",
        "GestureState",
        "Namespace",
        "Bindable",
        "ScaledMetric",
    }
)

NONDETERMINISM_RE = re.compile(
    r"\bDate\s*\(\s*\)|\bDate\.now\b|\bUUID\s*\(\s*\)|\bCFAbsoluteTimeGetCurrent\s*\(|\.\s*random\s*\("
)
TASK_SPAWN_RE = re.compile(r"\bTask\s*(?:\.\s*detached\s*)?(?:\([^)]*\))?\s*\{")


STATEMENT_KINDS: tuple[str, ...] = (
    "AWAIT",
    "IO",
    "ERROR_RAIL",
    "BRANCH",
    "LOOP",
    "RETURN",
    "MUTATE",
    "BIND",
    "CALL",
    "COMPUTE",
)

_IO_LINE_RE = re.compile(
    r"\b(?:FileManager|URLSession|UserDefaults|SecItem\w+|NSFileCoordinator|NSMetadataQuery|"
    r"NotificationCenter|WKWebView|AVPlayer|AVAudioPlayer|AVAudioSession|BGTaskScheduler|"
    r"CGImageSource\w+|sqlite3_\w+|UIPasteboard|NSPasteboard|NSWorkspace|lstat|opendir|readdir)\b"
)
_MUTATE_LINE_RE = re.compile(
    r"^(?:self\.)?[A-Za-z_][A-Za-z0-9_.\[\]]*\s*(?:\+=|-=|\*=|/=|&\+=|=(?!=))"
)
_CALL_LINE_RE = re.compile(r"\b[A-Za-z_][A-Za-z0-9_]*\s*\(")


def classify_statement(line: str) -> str:
    stripped = line.strip()
    if not stripped or stripped in {"{", "}", "})", "])", ")", "]"} or stripped.startswith("//"):
        return "STRUCT"
    if stripped.startswith(("catch", "} catch", "throw ", "rethrow")) or (
        stripped.startswith("guard ") and ("throw " in stripped or "return" in stripped)
    ):
        return "ERROR_RAIL"
    if _IO_LINE_RE.search(stripped):
        return "IO"
    if "await " in stripped:
        return "AWAIT"
    if stripped.startswith(("for ", "while ", "repeat ", "repeat{")):
        return "LOOP"
    if stripped.startswith(("if ", "} else", "else ", "else{", "switch ", "case ", "default:", "guard ", "do ", "do{")):
        return "BRANCH"
    if stripped.startswith(("return", "break", "continue")):
        return "RETURN"
    if stripped.startswith(("let ", "var ")):
        return "BIND"
    if _MUTATE_LINE_RE.match(stripped):
        return "MUTATE"
    if _CALL_LINE_RE.search(stripped):
        return "CALL"
    return "COMPUTE"


@dataclass(frozen=True)
class StructuralBudgets:
    max_brace_depth: int = 5
    max_catch_mechanics_lines: int = 4
    max_io_families_per_adapter: int = 1


BUDGETS = StructuralBudgets()


# Forbidden role combinations inside a single file (symmetric).
FORBIDDEN_FILE_ROLE_PAIRS: frozenset[tuple[str, str]] = frozenset(
    {
        ("View", "Adapter"),
        ("View", "Orchestrator"),
        ("View", "Reducer"),
        ("Reducer", "Adapter"),
        ("Selector", "Adapter"),
        ("Orchestrator", "Adapter"),
        ("Effector", "Adapter"),
    }
)


def is_forbidden_role_pair(role_a: str, role_b: str) -> bool:
    if role_a == role_b:
        return False
    return (role_a, role_b) in FORBIDDEN_FILE_ROLE_PAIRS or (
        role_b,
        role_a,
    ) in FORBIDDEN_FILE_ROLE_PAIRS
