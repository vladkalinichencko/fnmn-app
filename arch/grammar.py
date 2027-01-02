"""Closed architectural grammar and capability matrix for Swift code.

Four orthogonal roles govern every type:
  - Pure:    deterministic data, models, protocols, reducers, selectors, algorithms (zero IO, zero async)
  - Flow:    async orchestration, coordinators, concurrency effectors (zero raw OS APIs)
  - Adapter: capability boundaries over Apple/OS APIs (related OS APIs may cooperate freely)
  - View:    passive SwiftUI/UIKit presentation (zero Task spawns, zero async, zero raw OS IO)
"""

from __future__ import annotations

from dataclasses import dataclass
import re

ROLES: tuple[str, ...] = (
    "Pure",
    "Flow",
    "Adapter",
    "View",
)

CONSTRUCTS: tuple[str, ...] = (
    "observable_attr",
    "swiftui_property",
    "static_mutable_var",
    "async_func",
    "unstructured_task",
    "os_channel",
    "unsafe_escape",
)

# OK   = permitted in this role
# FORB = forbidden in this role (compile-time arch error)
CAPABILITY_MATRIX: dict[str, dict[str, str]] = {
    "Pure": {
        "observable_attr": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "FORB",
        "unstructured_task": "FORB",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "Flow": {
        "observable_attr": "OK",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "OK",
        "unstructured_task": "OK",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
    "Adapter": {
        "observable_attr": "FORB",
        "swiftui_property": "FORB",
        "static_mutable_var": "FORB",
        "async_func": "OK",
        "unstructured_task": "OK",
        "os_channel": "OK",
        "unsafe_escape": "FORB",
    },
    "View": {
        "observable_attr": "FORB",
        "swiftui_property": "OK",
        "static_mutable_var": "FORB",
        "async_func": "FORB",
        "unstructured_task": "FORB",
        "os_channel": "FORB",
        "unsafe_escape": "FORB",
    },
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


BUDGETS = StructuralBudgets()


# Hard walls only: UI Views never live beside raw OS IO Adapters.
FORBIDDEN_FILE_ROLE_PAIRS: frozenset[tuple[str, str]] = frozenset(
    {
        ("View", "Adapter"),
    }
)


def is_forbidden_role_pair(role_a: str, role_b: str) -> bool:
    if role_a == role_b:
        return False
    return (role_a, role_b) in FORBIDDEN_FILE_ROLE_PAIRS or (
        role_b,
        role_a,
    ) in FORBIDDEN_FILE_ROLE_PAIRS
