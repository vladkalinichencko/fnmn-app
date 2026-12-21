#!/usr/bin/env python3
"""The guards for a change, in one place. CI and the agent before a PR both run this file.

    python3 scripts/guards.py                 # diff checks, SwiftLint, lint self-test, swift test
    python3 scripts/guards.py --app           # also build the REED app for the iOS Simulator
    python3 scripts/guards.py --base origin/master

Diff checks read only the lines the change adds (against --base, committed or not), so code that was
already in the repository never fails them. Source-level rules live in .swiftlint.yml; the source checks
below read every tracked file, comments included.
"""

import argparse
import io
import json
import re
import shutil
import subprocess
import sys
import tokenize
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent
SCOPE = ["App", "Packages", "Sources", "Tests", "AGENTS.md", ".swiftlint.yml", ".github"]
SERVER_LINT_PATHS = [
    "server/net",
    "server/adapters",
    "server/service.py",
    "server/jobs.py",
    "server/importer.py",
    "server/narration.py",
    "server/sources.py",
    "server/package.py",
    "server/markdown.py",
    "server/publisher.py",
    "server/tests/test_architecture.py",
    "server/tests/test_web.py",
    "server/tests/test_chrome.py",
    "server/tests/test_narration.py",
]

CYRILLIC = re.compile(r"[\u0400-\u04FF]")
ONE_LINE_BLOCK = re.compile(
    r"^\s*(?:(?:public|private|fileprivate|internal|static|final|override|mutating|@ViewBuilder|@discardableResult)\s+)*"
    r"(?:func|var|if|else|guard|for|while|init)\b.*\{[^{}]*\}\s*$"
)
ELSE_ONE_LINE = re.compile(r"^\s*\}\s*else\b.*\{[^{}]*\}\s*$")
AMONG = re.compile(r"\bamong\s*:|\?\?\s*items\b")
STRING_LITERAL = re.compile(r'"(?:[^"\\]|\\.)*"')
COMMENT_IN_CODE = re.compile(r"//|/\*")
DECLARATION_HEAD = re.compile(
    r"^\s*(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|private|fileprivate|internal|open|static|class|final|override|weak|unowned|lazy)\s+)*"
    r"(?:let|var)\s+"
)
CHAINED_BINDING = re.compile(r"^\s*(?:[A-Za-z_][A-Za-z0-9_]*|`[^`]+`|\([^)]*\))\s*[:=]")


def comma_chained_declaration(line):
    """Reject multiple comma-separated let/var bindings on one Swift line without touching if/guard/case."""
    masked = STRING_LITERAL.sub('""', line)
    head = DECLARATION_HEAD.match(masked)
    if not head:
        return False
    rest = masked[head.end():]
    depth = 0
    for index, ch in enumerate(rest):
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth = max(depth - 1, 0)
        elif ch == "," and depth == 0:
            if CHAINED_BINDING.match(rest[index + 1:]):
                return True
    return False


def comment_in(line):
    """A comment anywhere on the line, whatever the form: a doc comment, a note after code, a block."""
    return bool(COMMENT_IN_CODE.search(STRING_LITERAL.sub('""', line)))
RUNTIME_PATHS = ("/out/", "/profiles/", "/__pycache__/", "/.build/", "/.venv/")


def run(args, **kwargs):
    return subprocess.run(args, cwd=ROOT, text=True, capture_output=True, **kwargs)


def added_lines(base):
    """Yields (path, line number, text) for every line this change adds inside SCOPE."""
    diff = run(["git", "diff", "--unified=0", base, "--", *SCOPE])
    if diff.returncode != 0:
        sys.exit(f"git diff against {base} failed: {diff.stderr.strip()}")
    path, number = None, 0
    for line in diff.stdout.split("\n"):
        if line.startswith("+++ b/"):
            path = line[6:]
        elif line.startswith("@@"):
            number = int(re.search(r"\+(\d+)", line).group(1))
        elif line.startswith("+") and path:
            yield path, number, line[1:]
            number += 1
    untracked = run(["git", "ls-files", "--others", "--exclude-standard", "--", *SCOPE]).stdout.split()
    for path in untracked:
        try:
            lines = (ROOT / path).read_text().split("\n")
        except (OSError, UnicodeDecodeError):
            continue
        for number, text in enumerate(lines, 1):
            yield path, number, text


def diff_violations(base):
    found = []
    for path, number, text in added_lines(base):
        is_swift = path.endswith(".swift")
        if CYRILLIC.search(text):
            found.append((path, number, "cyrillic", "Russian text in a change; the repository is written in English"))
        if is_swift and comment_in(text):
            if not (path.endswith("Package.swift") and number == 1 and text.startswith("// swift-tools-version:")):
                found.append((path, number, "comment", "a comment in the code; the names and the shape carry the meaning"))
        if is_swift and (ONE_LINE_BLOCK.match(text) or ELSE_ONE_LINE.match(text)):
            found.append((path, number, "one-line block", "block body on one line; put the statements on their own lines"))
        if is_swift and AMONG.search(text):
            found.append((path, number, "among parameter", "a second code path for a cached list; derive the cache once instead"))
        if is_swift and comma_chained_declaration(text):
            found.append((path, number, "comma-chained declarations", "multiple bindings on one line; write one let or var declaration per line"))
    return found


def python_shadowing(root=ROOT):
    """A module inside a server package whose name is also a module at the server root is reached by a bare
    `from <name> import` as the root one, so the package's own file can only be imported by its full name.
    That is how `digest/sources.py` silently read the article link classifier instead of its own contract."""
    server = root / "server"
    top_level = {path.name for path in server.glob("*.py") if path.name != "__init__.py"}
    problems = []
    for path in sorted(server.glob("*/**/*.py")):
        parts = path.relative_to(server).parts
        if parts[0] == "tests" or "__pycache__" in parts:
            continue
        if path.name in top_level:
            problems.append(f"{path.relative_to(root)} shares its name with server/{path.name}; a bare import reads the root one")
    return problems


def browser_sandbox(root=ROOT):
    """The reader browser must stay headless and keep its undetectable-face flags. A windowed reader puts
    a Chrome window on the owner's screen; `--no-sandbox` is a flag Chrome reports to every page; without
    `--disable-blink-features=AutomationControlled` Chrome 136+ names itself webdriver to every page; a
    fixed debugging port would sit in the logs of every run."""
    path = root / "server" / "net" / "chrome.py"
    if not path.exists():
        return []
    source = path.read_text(encoding="utf-8")
    problems = []
    if "--no-sandbox" in source:
        problems.append("server/net/chrome.py launches Chrome with --no-sandbox")
    for flag in ("--headless=new", "--disable-blink-features=AutomationControlled", "--remote-debugging-port=0"):
        if flag not in source:
            problems.append(f"server/net/chrome.py lost the {flag} flag")
    return problems


def tracked_runtime_files(root=ROOT):
    """Generated files that git tracks: the working store, a logged-in browser profile, build products, caches.
    A profile in the repository would carry someone's sessions with it."""
    listed = subprocess.run(["git", "ls-files"], cwd=root, text=True, capture_output=True)
    if listed.returncode != 0:
        return []
    return [path for path in listed.stdout.splitlines() if any(part in f"/{path}" for part in RUNTIME_PATHS)]


def swift_comments(path: Path, name: str) -> list[str]:
    """Comment lines in a Swift file, skipping strings, including the multiline ones."""
    problems = []
    in_multiline = False
    for number, line in enumerate(path.read_text(encoding="utf-8").split("\n"), 1):
        if line.count('"""') % 2 == 1:
            in_multiline = not in_multiline
            continue
        if in_multiline:
            continue
        if number == 1 and name.endswith("Package.swift") and line.startswith("// swift-tools-version:"):
            continue
        masked = re.sub(r'#+"(?:[^"]|"(?!#))*"#+|"(?:[^"\\]|\\.)*"', lambda m: "x" * len(m.group()), line)
        if comment_in(masked):
            problems.append(f"{name}:{number} carries a comment")
    return problems


def python_comments(path: Path, name: str) -> list[str]:
    problems = []
    with path.open(encoding="utf-8") as source:
        for token in tokenize.generate_tokens(source.readline):
            if token.type == tokenize.COMMENT and not (token.start[0] == 1 and token.line.startswith("#!")):
                problems.append(f"{name}:{token.start[0]} carries a comment")
    return problems


def comments_in_sources(root=ROOT):
    """No comments anywhere in the tracked sources, not only in a change. The vendored packages keep theirs."""
    listed = subprocess.run(["git", "ls-files"], cwd=root, text=True, capture_output=True)
    if listed.returncode != 0:
        return []
    problems = []
    for path in listed.stdout.splitlines():
        top = path.split("/")[0]
        if not (root / path).exists():
            continue
        if path.endswith(".swift") and top in ("App", "Packages", "Sources", "Tests"):
            problems += swift_comments(root / path, path)
        elif path.endswith(".py") and top in ("server", "scripts"):
            problems += python_comments(root / path, path)
    return problems


def swift_style_in_sources(root=ROOT):
    """No one-line block bodies or comma-chained declarations anywhere in App/REED or Sources/REEDCore."""
    listed = subprocess.run(["git", "ls-files"], cwd=root, text=True, capture_output=True)
    if listed.returncode != 0:
        return []
    problems = []
    for path in listed.stdout.splitlines():
        if not path.endswith(".swift"):
            continue
        if not (
            path.startswith("App/REED/")
            or path.startswith("Sources/REEDCore/")
            or path.startswith("Packages/REEDDesignSystem/")
        ):
            continue
        file = root / path
        if not file.exists():
            continue
        for number, text in enumerate(file.read_text(errors="replace").splitlines(), 1):
            if ONE_LINE_BLOCK.match(text) or ELSE_ONE_LINE.match(text):
                problems.append(f"{path}:{number} has a one-line block")
            if comma_chained_declaration(text):
                problems.append(f"{path}:{number} has comma-chained declarations")
    return problems


def source_checks():
    problems = (
        python_shadowing()
        + browser_sandbox()
        + [f"{path} is tracked but generated" for path in tracked_runtime_files()]
        + comments_in_sources()
        + swift_style_in_sources()
    )
    for problem in problems:
        print(problem)
    if problems:
        sys.exit(f"FAILED: {len(problems)} source problem(s)")


def source_self_test():
    """The same checks, on a tree grown to break them: a shadowed module name, a sandboxed launch and a
    tracked working file."""
    with TemporaryDirectory() as folder:
        root = Path(folder)
        (root / "server" / "digest").mkdir(parents=True)
        (root / "server" / "package.py").write_text("")
        (root / "server" / "digest" / "package.py").write_text("")
        if not python_shadowing(root):
            sys.exit("FAILED: the shadowing check missed a module named like a root module")
    with TemporaryDirectory() as folder:
        root = Path(folder)
        (root / "server" / "net").mkdir(parents=True)
        (root / "server" / "net" / "chrome.py").write_text('FLAGS = ["--no-sandbox"]\n')
        if not browser_sandbox(root):
            sys.exit("FAILED: the browser check missed a Chrome launch with --no-sandbox")
    with TemporaryDirectory() as folder:
        root = Path(folder)
        (root / "server" / "net").mkdir(parents=True)
        (root / "server" / "net" / "chrome.py").write_text('FLAGS = ["--remote-debugging-port=9222"]\n')
        if not browser_sandbox(root):
            sys.exit("FAILED: the browser check missed a reader with a fixed debugging port")
    with TemporaryDirectory() as folder:
        root = Path(folder)
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        working = root / "server" / "digest" / "out" / "posts.jsonl"
        working.parent.mkdir(parents=True)
        working.write_text("")
        subprocess.run(["git", "add", "-f", str(working)], cwd=root, check=True)
        if not tracked_runtime_files(root):
            sys.exit("FAILED: the runtime check missed a tracked working file")
    with TemporaryDirectory() as folder:
        root = Path(folder)
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        (root / "Sources").mkdir()
        swift = root / "Sources" / "A.swift"
        swift.write_text('let text = """\n// not a comment\n"""\n/// a doc comment\nlet x = 1\n')
        (root / "server").mkdir()
        (root / "server" / "a.py").write_text('markdown = "# not a comment"\n# a comment\n')
        subprocess.run(["git", "add", "-f", str(swift), str(root / "server" / "a.py")], cwd=root, check=True)
        problems = comments_in_sources(root)
        if problems != ["Sources/A.swift:4 carries a comment", "server/a.py:2 carries a comment"]:
            sys.exit(f"FAILED: the comment check reads {problems}")
    with TemporaryDirectory() as folder:
        root = Path(folder)
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        (root / "Sources" / "REEDCore").mkdir(parents=True)
        swift = root / "Sources" / "REEDCore" / "Sample.swift"
        swift.write_text("func f() {\n    if true { return }\n    let a = 1, b = 2\n}\n")
        subprocess.run(["git", "add", "-f", str(swift)], cwd=root, check=True)
        problems = swift_style_in_sources(root)
        expected = [
            "Sources/REEDCore/Sample.swift:2 has a one-line block",
            "Sources/REEDCore/Sample.swift:3 has comma-chained declarations",
        ]
        if problems != expected:
            sys.exit(f"FAILED: the swift style source check reads {problems}")


def step(title, args, cwd=ROOT):
    print(f"==> {title}", flush=True)
    result = subprocess.run(args, cwd=cwd)
    if result.returncode != 0:
        sys.exit(f"FAILED: {title}")


def server_python() -> str:
    """The repository's server environment when it is there; CI installs the same packages for python3."""
    venv = ROOT / ".venv/bin/python"
    return str(venv) if venv.exists() else sys.executable


def find_tool(name: str) -> str:
    candidates = [
        ROOT / ".venv/bin" / name,
        Path.home() / ".local/share/python/shared/bin" / name,
    ]
    for candidate in candidates:
        if candidate.exists():
            return str(candidate)
    found = shutil.which(name)
    if found:
        return found
    sys.exit(f"FAILED: required tool {name!r} is not installed")


def diff_self_test():
    cases = [
        ("    /// A doc comment.", True),
        ("    // a note", True),
        ("    let count = 1 // a note", True),
        ("    /* a block */", True),
        ('    let url = URL(string: "https://x.org")!', False),
        ('    let text = "a // b"', False),
        ("    let half = total / 2", False),
        ("    let path = bundle.appending(path: \"search\")", False),
    ]
    for line, should in cases:
        if comment_in(line) != should:
            sys.exit(f"FAILED: the comment check reads {line!r} wrongly")

    declaration_cases = [
        ("    let a = 1, b = 2", True),
        ("    let reader = reader, index = index, annotations = annotations", True),
        ("    private var x = 0, y = 1", True),
        ("    let a = foo(1, 2), b = bar(3, 4)", True),
        ("    let a: Int, b: Int", True),
        ("    if let a = foo, let b = bar {", False),
        ("    guard let a = foo, let b = bar else {", False),
        ("    } else if let a = foo, let b = bar {", False),
        ("    case let .item(a, b):", False),
        ("    let (a, b) = (1, 2)", False),
        ("    let items = [1, 2, 3]", False),
        ("    let target = reader.target(index, text: text, quote: selected.text)", False),
        ('    let label = "a = 1, b = 2"', False),
        ("    let map: Dictionary<String, Int> = [:]", False),
        ("          let b = bar,", False),
    ]
    for line, should in declaration_cases:
        if comma_chained_declaration(line) != should:
            sys.exit(f"FAILED: the comma-chained declaration check reads {line!r} wrongly")


def lint_self_test():
    probe = ROOT / "App/REED/GuardProbe.swift"
    probe.write_text(
        "struct GuardProbe {\n    let count = LibraryQueries(LibrarySnapshot()).items.count\n}\n"
    )
    try:
        result = run(["swiftlint", "lint", "--quiet", str(probe)])
    finally:
        probe.unlink()
    if "snapshot_catalog_selector_in_view" not in result.stdout + result.stderr:
        sys.exit("FAILED: the lint rule did not catch a LibraryQueries( in App/")


def simulator_udid():
    """An available iPhone simulator, preferring already-booted or standard models over beta form factors."""
    result = run(["xcrun", "simctl", "list", "devices", "available", "--json"])
    if result.returncode != 0:
        sys.exit(f"xcrun simctl failed: {result.stderr.strip()}")
    devices = json.loads(result.stdout).get("devices", {})
    candidates = [
        device
        for runtime in sorted(devices, reverse=True)
        for device in devices[runtime]
        if device.get("isAvailable") and device["name"].startswith("iPhone")
    ]
    if not candidates:
        sys.exit("no available iPhone simulator for the app unit tests")
    for device in candidates:
        if device.get("state") == "Booted":
            return device["udid"]
    for device in candidates:
        if "Duo" not in device["name"]:
            return device["udid"]
    return candidates[0]["udid"]


def run_app_tests():
    udid = simulator_udid()
    command = [
        "xcodebuild", "-project", "App/REED.xcodeproj", "-scheme", "REED",
        "-destination", f"id={udid}", "-configuration", "Debug",
        "-only-testing:REEDTests", "test", "CODE_SIGNING_ALLOWED=NO",
    ]
    for attempt in (1, 2):
        print(f"==> test REED app (attempt {attempt})", flush=True)
        run(["xcrun", "simctl", "bootstatus", udid, "-b"])
        completed = subprocess.run(command, cwd=ROOT)
        if completed.returncode == 0:
            return
        if attempt == 1:
            print("retrying test REED app after simulator reset", flush=True)
            run(["xcrun", "simctl", "shutdown", udid])
    sys.exit("FAILED: test REED app")


def device_installer_test():
    result = subprocess.run(
        ["zsh", "-c", """
        xcrun() {
            if [[ $2 == list ]]; then
                print -r -- "$devices"
            else
                echo "$@"
                [[ "$*" != *phone* ]]
            fi
        }
        xcodebuild() {
            echo BUILD
        }
        source App/run-device.sh --all
        """, "installer"],
        cwd=ROOT,
        text=True,
        capture_output=True,
        env={"devices": json.dumps({"result": {"devices": [
            {"identifier": name, "hardwareProperties": {"deviceType": kind},
             "connectionProperties": {"pairingState": "paired", "transportType": transport}}
            for name, kind, transport in [
                ("phone", "iPhone", "localNetwork"), ("tablet", "iPad", "localNetwork"),
                ("sim", "iPhone", "sameMachine"), ("watch", "AppleWatch", "localNetwork")
            ]
        ]}})},
    )
    installs = re.findall(r"install app --device (\S+)", result.stdout)
    if result.returncode != 1 or installs != ["phone", "tablet"] or result.stdout.splitlines().count("BUILD") != 1:
        sys.exit(f"FAILED: device installer\n{result.stdout}{result.stderr}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", default="master")
    parser.add_argument("--app", action="store_true")
    options = parser.parse_args()

    if run(["git", "rev-parse", "--verify", "--quiet", options.base]).returncode != 0:
        sys.exit(f"base {options.base!r} does not exist; fetch it or pass --base")

    print(f"==> diff checks against {options.base}", flush=True)
    violations = diff_violations(options.base)
    for path, number, rule, message in violations:
        print(f"{path}:{number}: {rule}: {message}")
    if violations:
        sys.exit(f"FAILED: {len(violations)} diff violation(s)")

    print("==> source checks", flush=True)
    source_checks()
    source_self_test()
    device_installer_test()
    print("==> lint self-test", flush=True)
    diff_self_test()
    lint_self_test()
    step("ruff check", [find_tool("ruff"), "check", *SERVER_LINT_PATHS])
    step("pyright", [find_tool("pyright"), "--pythonpath", server_python()])
    step("swiftlint --strict", ["swiftlint", "--strict"])
    step("swift test", ["swift", "test"])
    step("REEDDesignSystem tests", ["swift", "test", "--package-path", "Packages/REEDDesignSystem"])
    step("REED Server tests", ["swift", "test", "--package-path", "App/REEDServer"])
    step(
        "server tests",
        [server_python(), "-m", "unittest", "discover", "-s", "tests"],
        cwd=ROOT / "server",
    )
    step(
        "pdf-book tests",
        [server_python(), "-m", "unittest", "discover", "-s", "pdf-book", "-p", "test_*.py"],
        cwd=ROOT / "server",
    )
    if options.app:
        step(
            "build REED app",
            [
                "xcodebuild", "-project", "App/REED.xcodeproj", "-scheme", "REED",
                "-destination", "generic/platform=iOS Simulator", "-configuration", "Debug",
                "build", "CODE_SIGNING_ALLOWED=NO",
            ],
        )
        step(
            "build REED Mac Catalyst app",
            [
                "xcodebuild", "-project", "App/REED.xcodeproj", "-scheme", "REED",
                "-destination", "generic/platform=macOS,variant=Mac Catalyst", "-configuration", "Debug",
                "build", "CODE_SIGNING_ALLOWED=NO",
            ],
        )
        run_app_tests()
    print("All guards passed.")


if __name__ == "__main__":
    main()
