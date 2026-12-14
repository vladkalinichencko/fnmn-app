"""Architecture invariants for the REED Python server, verified by AST across every file."""

from __future__ import annotations

import ast
import unittest
from pathlib import Path

from adapters import pdf as pdf_adapter
from adapters.registry import ADAPTERS
from net import chrome
from sources import SPECS

SERVER = Path(__file__).resolve().parents[1]


def _imported_modules(path: Path) -> set[str]:
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    modules: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                modules.add(alias.name)
        elif isinstance(node, ast.ImportFrom) and node.module:
            modules.add(node.module)
            for alias in node.names:
                modules.add(f"{node.module}.{alias.name}")
    return modules


def _has_forbidden(imported: set[str], forbidden: set[str]) -> list[str]:
    hits = []
    for name in sorted(imported):
        for prefix in forbidden:
            if name == prefix or name.startswith(f"{prefix}."):
                hits.append(name)
                break
    return hits


def _live_server_files() -> list[Path]:
    files = [
        SERVER / name
        for name in (
            "service.py",
            "jobs.py",
            "importer.py",
            "narration.py",
            "sources.py",
            "package.py",
            "markdown.py",
            "publisher.py",
        )
    ]
    files += sorted((SERVER / "net").glob("*.py"))
    files += sorted((SERVER / "adapters").glob("*.py"))
    return [path for path in files if path.name != "__init__.py"]


class ServerArchitectureTests(unittest.TestCase):
    def test_only_net_http_imports_httpx(self):
        offenders = []
        for path in _live_server_files():
            if path == SERVER / "net" / "http.py":
                continue
            if _has_forbidden(_imported_modules(path), {"httpx"}):
                offenders.append(path.relative_to(SERVER).as_posix())
        self.assertEqual(offenders, [], f"httpx leaked outside net/http.py: {offenders}")

    def test_only_net_chrome_imports_websocket(self):
        offenders = []
        for path in _live_server_files():
            if path == SERVER / "net" / "chrome.py":
                continue
            if _has_forbidden(_imported_modules(path), {"websocket"}):
                offenders.append(path.relative_to(SERVER).as_posix())
        self.assertEqual(offenders, [], f"websocket leaked outside net/chrome.py: {offenders}")

    def test_layer_dependencies_point_strictly_downward(self):
        rules: list[tuple[list[Path], set[str]]] = [
            (
                list((SERVER / "net").glob("*.py")),
                {"adapters", "importer", "jobs", "narration", "service", "digest", "sources", "package", "markdown", "publisher"},
            ),
            (
                [SERVER / name for name in ("sources.py", "package.py", "markdown.py", "publisher.py")],
                {"adapters", "importer", "jobs", "narration", "service", "digest", "net.chrome"},
            ),
            (
                [path for path in (SERVER / "adapters").glob("*.py") if path.name not in {"__init__.py", "registry.py"}],
                {"importer", "jobs", "narration", "service", "digest", "net.chrome"},
            ),
            (
                [SERVER / "importer.py"],
                {"jobs", "narration", "service", "digest", "net.chrome"},
            ),
            (
                [SERVER / "narration.py"],
                {"adapters", "importer", "jobs", "service", "digest", "net"},
            ),
            (
                [SERVER / "jobs.py"],
                {"adapters", "service", "digest", "net.chrome"},
            ),
            (
                [SERVER / "service.py"],
                {"adapters", "importer", "net", "digest"},
            ),
        ]
        violations = []
        for paths, forbidden in rules:
            for path in paths:
                if path.name == "__init__.py":
                    continue
                bad = _has_forbidden(_imported_modules(path), forbidden)
                if bad:
                    violations.append(f"{path.relative_to(SERVER).as_posix()} imports {bad}")
        self.assertEqual(violations, [], f"layer boundary violations: {violations}")

    def test_every_importable_source_spec_has_an_adapter_and_no_orphans_exist(self):
        expected = {spec.kind for spec in SPECS if spec.importable}
        self.assertEqual(set(ADAPTERS), expected)

    def test_no_blind_except_exception_in_live_server(self):
        offenders = []
        for path in _live_server_files():
            tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
            for node in ast.walk(tree):
                if not isinstance(node, ast.ExceptHandler):
                    continue
                if isinstance(node.type, ast.Name) and node.type.id == "Exception":
                    reraises = bool(node.body) and isinstance(node.body[-1], ast.Raise)
                    if not reraises:
                        offenders.append(f"{path.relative_to(SERVER).as_posix()}:{node.lineno}")
        self.assertEqual(offenders, [], f"blind except Exception found: {offenders}")

    def test_service_uses_lifespan_not_deprecated_on_event(self):
        source = (SERVER / "service.py").read_text(encoding="utf-8")
        self.assertNotIn("on_event(", source)
        self.assertIn("lifespan=", source)

    def test_chrome_profiles_live_in_application_support(self):
        expected = Path.home() / "Library" / "Application Support" / "REED" / "digest-profiles"
        self.assertEqual(chrome.PROFILES, expected)

    def test_pdf_cache_lives_in_application_support(self):
        expected = Path.home() / "Library" / "Application Support" / "REED" / "pdf-cache"
        self.assertEqual(pdf_adapter._CACHE, expected)

    def test_http_and_web_delegate_retries_to_net_retry(self):
        for name in ("http.py", "web.py"):
            imported = _imported_modules(SERVER / "net" / name)
            self.assertIn("net.retry", imported, f"net/{name} must delegate retries to net.retry")
            self.assertNotIn("time", imported, f"net/{name} must not hand-roll retry sleeps")

    def test_json_state_persistence_uses_atomic_replace(self):
        for rel in ("jobs.py", "pdf-book/run-ocr2.py", "pdf-book/ocr_jobs.py"):
            source = (SERVER / rel).read_text(encoding="utf-8")
            self.assertIn(".replace(", source, f"{rel} must persist JSON state atomically with .replace()")

    def test_service_tests_isolate_live_job_and_library_paths(self):
        source = (SERVER / "tests" / "test_service.py").read_text(encoding="utf-8")
        setup_block = source.split("def setUp(self):", 1)[1].split("def test_", 1)[0]
        self.assertIn("jobs._FILES", setup_block)
        self.assertIn("jobs._LIBRARY", setup_block)


if __name__ == "__main__":
    unittest.main()
