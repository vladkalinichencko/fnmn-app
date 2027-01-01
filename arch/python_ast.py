"""Python AST parser for the REED server layer graph and role checks."""

from __future__ import annotations

import ast
from dataclasses import dataclass, field
from pathlib import Path


@dataclass
class PythonFileIR:
    path: str
    module: str
    imports: set[str] = field(default_factory=set)
    has_blind_except: list[int] = field(default_factory=list)


def parse_python_server(root: Path, server_dir: str = "server") -> list[PythonFileIR]:
    server = root / server_dir
    if not server.exists():
        return []
    targets: list[Path] = []
    for name in ("service.py", "jobs.py", "importer.py", "narration.py", "sources.py", "package.py", "markdown.py", "publisher.py"):
        candidate = server / name
        if candidate.exists():
            targets.append(candidate)
    for sub in ("net", "adapters"):
        folder = server / sub
        if folder.exists():
            targets.extend(sorted(p for p in folder.glob("*.py") if p.name != "__init__.py"))

    results: list[PythonFileIR] = []
    for path in targets:
        rel = path.relative_to(server)
        module = rel.parts[0] if len(rel.parts) > 1 else path.stem
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        imports: set[str] = set()
        blind_lines: list[int] = []
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    imports.add(alias.name.split(".")[0])
            elif isinstance(node, ast.ImportFrom) and node.module:
                imports.add(node.module.split(".")[0])
            elif isinstance(node, ast.ExceptHandler):
                if isinstance(node.type, ast.Name) and node.type.id == "Exception":
                    reraises = bool(node.body) and isinstance(node.body[-1], ast.Raise)
                    if not reraises:
                        blind_lines.append(node.lineno)
        results.append(
            PythonFileIR(
                path=path.relative_to(root).as_posix(),
                module=module,
                imports=imports,
                has_blind_except=blind_lines,
            )
        )
    return results
