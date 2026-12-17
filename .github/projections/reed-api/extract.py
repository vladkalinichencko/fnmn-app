import ast
import re
from pathlib import Path

from projections import request, result

client = "App/REED/Server/ServerClient.swift"
service = "server/service.py"
files = set(request.files())
entities = {}
links = {}


def connect(method, path, function, source):
    route = method.upper() + " /" + re.sub(r"\\\([^)]+\)|\{[^}]+\}", "{id}", path.lstrip("/"))
    side = "Swift" if source == client else "FastAPI"
    key = f"{side}:{function}"
    entities[key] = {
        "kind": side,
        "label": function,
        "evidence": [{"kind": "file", "source": source}],
    }
    entities[route] = {"kind": "HTTP", "label": route}
    start, end = (key, route) if source == client else (route, key)
    links[f"{start}->{end}"] = {"kind": "request", "from": start, "to": end}


if service in files:
    for handler in ast.parse((Path(request.root) / service).read_text()).body:
        if not isinstance(handler, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        for decorator in handler.decorator_list:
            if isinstance(decorator, ast.Call) and ast.unparse(decorator.func).startswith("app."):
                connect(decorator.func.attr, ast.literal_eval(decorator.args[0]), handler.name, service)

if client in files:
    swift = (Path(request.root) / client).read_text()
    for body in re.split(r"(?m)^\s*(?:private )?func ", swift)[1:]:
        for variable, path in re.findall(r'(\w+) = authorizedRequest\(\s*path: "([^"]+)"', body):
            method = re.search(rf'\b{variable}\.httpMethod = "(\w+)"', body)
            connect(method[1] if method else "GET", path, body.split("(")[0], client)

result(entities=entities, relationships=links)
