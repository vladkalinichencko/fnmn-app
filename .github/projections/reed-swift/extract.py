import re
from collections import defaultdict
from pathlib import Path

from projections import request, result

owners = defaultdict(set)
references = defaultdict(set)
files = defaultdict(list)
edges = {}
for file in sorted(request.files()):
    if not file.endswith(".swift"):
        continue
    if file.startswith("App/REED/"):
        area = file.split("/")[2] if file.count("/") > 2 else "App"
    elif file.startswith("Sources/REEDCore/"):
        area = "REEDCore"
    elif file.startswith("Packages/REEDDesignSystem/Sources/"):
        area = "REEDDesignSystem"
    else:
        continue
    files[area].append(file)
    source = (Path(request.root) / file).read_text()
    code = re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', " ", source, flags=re.DOTALL)
    for name in re.findall(r"(?m)^(?:\w+ )*(?:struct|class|enum|actor|protocol|typealias) ([A-Z]\w*)", code):
        owners[name].add(area)
    references[area].update(re.findall(r"\b[A-Z]\w*", code))

for area, names in references.items():
    for name in sorted(names):
        if len(owners[name]) != 1 or area in owners[name]:
            continue
        target = next(iter(owners[name]))
        edge = edges.setdefault(f"{area}->{target}", {
            "kind": "references",
            "from": area,
            "to": target,
            "data": {"types": []},
        })
        edge["data"]["types"].append(name)

entities = {
    area: {
        "kind": "package" if area.startswith("REED") else "folder",
        "label": area,
        "evidence": [{"kind": "file", "source": path} for path in paths],
    }
    for area, paths in files.items()
}
result(entities=entities, relationships=edges)
