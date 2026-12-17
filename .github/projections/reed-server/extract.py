import ast
import re
from pathlib import Path

from projections import request, result

modules = {}
edges = {}
for file in request.files():
    if not re.fullmatch(r"server/(?:(?:adapters|net)/)?\w+\.py", file):
        continue
    module = file.split("/")[1].removesuffix(".py")
    modules.setdefault(module, []).append(file)

for module, files in modules.items():
    for file in sorted(files):
        tree = ast.parse((Path(request.root) / file).read_text())
        for node in ast.walk(tree):
            if isinstance(node, ast.ImportFrom):
                imports = [node.module or ""]
            elif isinstance(node, ast.Import):
                imports = [alias.name for alias in node.names]
            else:
                continue
            for name in imports:
                target = name.partition(".")[0]
                if target not in modules or target == module:
                    continue
                edge = edges.setdefault(f"{module}->{target}", {
                    "kind": "imports",
                    "from": module,
                    "to": target,
                    "evidence": [],
                })
                evidence = {"kind": "file", "source": file}
                if evidence not in edge["evidence"]:
                    edge["evidence"].append(evidence)

entities = {
    module: {
        "kind": "package" if "/" in files[0][7:] else "module",
        "label": module,
        "evidence": [{"kind": "file", "source": file} for file in sorted(files)],
    }
    for module, files in modules.items()
}
result(entities=entities, relationships=edges)
