from __future__ import annotations

import json
from typing import Any


def render_html(model: dict[str, Any]) -> str:
    payload = json.dumps(model, ensure_ascii=False).replace("</", "<\\/")
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>ImportJobs.send · Graph</title>
<script src="./elk.bundled.js"></script>
<style>
  * {{ box-sizing: border-box; }}
  html, body {{
    margin: 0; height: 100%; overflow: hidden; background: #fafafa;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
    color: #111827; user-select: none;
  }}
  #stage {{
    position: fixed; inset: 0; overflow: hidden; cursor: grab;
    background-image: radial-gradient(#e5e7eb 1px, transparent 1px);
    background-size: 20px 20px;
  }}
  #stage.panning {{ cursor: grabbing; }}
  svg {{ position: absolute; inset: 0; width: 100%; height: 100%; display: block; }}
  .hud {{
    position: fixed; top: 12px; left: 12px; right: 12px; z-index: 20;
    display: flex; align-items: center; gap: 8px; pointer-events: none;
  }}
  .hud > * {{ pointer-events: auto; }}
  .pill {{
    background: rgba(255,255,255,0.95); backdrop-filter: blur(10px);
    border: 1px solid #e2e8f0; border-radius: 99px;
    padding: 5px 11px; font-size: 11.5px; display: inline-flex; align-items: center; gap: 7px;
  }}
  button.pill {{ cursor: pointer; font-weight: 500; }}
  button.pill:hover {{ border-color: #111827; }}
  .ok {{ font-family: ui-monospace, Menlo, monospace; font-weight: 700; color: #059669; }}
  .bad {{ font-family: ui-monospace, Menlo, monospace; font-weight: 700; color: #dc2626; }}
  .dot {{ width: 7px; height: 7px; border-radius: 99px; display: inline-block; }}
  .spacer {{ flex: 1; }}
  .edge {{ fill: none; stroke-linecap: round; stroke-linejoin: round; transition: opacity 0.14s, stroke-width 0.12s; }}
  .edge.kind-flow {{ stroke: #475569; stroke-width: 1.5; }}
  .edge.kind-yes {{ stroke: #059669; stroke-width: 1.6; }}
  .edge.kind-no {{ stroke: #94a3b8; stroke-width: 1.4; }}
  .edge.kind-loop {{ stroke: #7c3aed; stroke-width: 1.5; }}
  .edge.kind-call {{ stroke: #2563eb; stroke-width: 1.6; opacity: 0.72; }}
  .edge.kind-http {{ stroke: #ea580c; stroke-width: 2.0; stroke-dasharray: 6 3; }}
  .edge.kind-err {{ stroke: #dc2626; stroke-width: 1.6; stroke-dasharray: 4 3; }}
  .edge.dim {{ opacity: 0.08; }}
  .edge.hi {{ opacity: 1; stroke-width: 2.4; }}
  .edge-lbl {{
    paint-order: stroke; stroke: #fafafa; stroke-width: 4px; stroke-linejoin: round;
    font-size: 9px; font-weight: 700; pointer-events: none;
  }}
  .node {{ cursor: default; transition: opacity 0.14s; }}
  .node.dim {{ opacity: 0.16; }}
  #tip {{
    position: fixed; z-index: 30; pointer-events: none; display: none;
    background: #111827; color: #fff; padding: 6px 10px; border-radius: 8px;
    font-size: 11px; font-family: ui-monospace, Menlo, monospace;
    box-shadow: 0 8px 20px rgba(0,0,0,0.2); max-width: 420px;
  }}
</style>
</head>
<body>
<div class="hud">
  <span class="pill"><strong>ImportJobs.send</strong><span class="ok" id="cov"></span><span class="ok" id="verify"></span></span>
  <span class="pill">
    <span style="display:inline-flex;align-items:center;gap:4px;color:#475569"><i class="dot" style="background:#475569"></i>flow</span>
    <span style="display:inline-flex;align-items:center;gap:4px;color:#475569"><i class="dot" style="background:#2563eb"></i>call</span>
    <span style="display:inline-flex;align-items:center;gap:4px;color:#475569"><i class="dot" style="background:#ea580c"></i>HTTP</span>
    <span style="display:inline-flex;align-items:center;gap:4px;color:#475569"><i class="dot" style="background:#dc2626"></i>error</span>
    <span style="display:inline-flex;align-items:center;gap:4px;color:#475569"><i class="dot" style="background:#111827"></i>cond</span>
  </span>
  <div class="spacer"></div>
  <button class="pill" id="btnFit">Fit</button>
</div>
<div id="stage"><svg id="svg"><defs id="defs"></defs><g id="world"></g></svg></div>
<div id="tip"></div>

<script id="data" type="application/json">{payload}</script>
<script>
const MODEL = JSON.parse(document.getElementById("data").textContent);
const NS = "http://www.w3.org/2000/svg";
const stage = document.getElementById("stage");
const world = document.getElementById("world");
const defs = document.getElementById("defs");
const tip = document.getElementById("tip");
const elk = new ELK();

document.getElementById("cov").textContent = `${{MODEL.coverage.mapped}}/${{MODEL.coverage.total}}`;

function splitWords(s) {{
  if (!s) return "";
  return String(s)
    .replace(/^_+/, "")
    .replace(/([a-z0-9])([A-Z])/g, "$1 $2")
    .replace(/([A-Z]+)([A-Z][a-z])/g, "$1 $2")
    .replace(/_/g, " ")
    .replace(/\\s+/g, " ")
    .trim()
    .toLowerCase();
}}

function fmtExpr(e) {{
  if (!e) return "";
  if (["try", "await", "opt_try", "force_try", "opt_eval"].includes(e.kind)) return fmtExpr(e.arg);
  if (e.kind === "closure") return e.body ? fmtExpr(e.body) : "fn";
  if (e.kind === "ref") return splitWords(e.name);
  if (e.kind === "literal") return e.litKind === "string" ? `"${{e.value}}"` : String(e.value);
  if (e.kind === "member") return e.name;
  if (e.kind === "array") return `${{(e.items || []).length}} items`;
  if (e.kind === "field") {{
    if (e.base?.name === "self") return splitWords(e.field);
    return `${{fmtExpr(e.base)}}.${{splitWords(e.field)}}`;
  }}
  if (e.kind === "unary") return `${{e.op === "!" ? "not " : e.op}}${{fmtExpr(e.arg)}}`;
  if (e.kind === "binary") {{
    const ops = {{ "&&": "and", "||": "or", ">=": "≥", "<=": "≤", "!=": "≠", "*": "×", "-": "−" }};
    return `${{fmtExpr(e.left)}} ${{ops[e.op] || e.op}} ${{fmtExpr(e.right)}}`;
  }}
  if (e.kind === "match") {{
    if (e.pattern === "some") {{
      const v = fmtExpr(e.value);
      return e.binding ? `${{splitWords(e.binding)}} ← ${{v}}?` : `has ${{v}}`;
    }}
    if (e.pattern === "type") return `${{fmtExpr(e.value)}}?`;
    return `${{fmtExpr(e.value)}} is ${{splitWords(e.pattern)}}`;
  }}
  if (e.kind === "raw") return "";
  if (e.kind === "ternary") return `${{fmtExpr(e.cond)}} ? ${{fmtExpr(e.then)}} : ${{fmtExpr(e.else)}}`;
  if (e.kind === "call") {{
    const cname = splitWords(e.callee?.name || e.callee?.field || "call");
    const args = (e.args || []).slice(0, 2).map((a) => fmtExpr(a.value)).filter(Boolean).join(", ");
    return args ? `${{cname}}(${{args}})` : `${{cname}}()`;
  }}
  return e.name || "";
}}

function trunc(s, n = 34) {{
  return s.length > n ? s.slice(0, n - 1) + "…" : s;
}}

function el(tag, attrs = {{}}, parent = world) {{
  const n = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v !== undefined && v !== null) n.setAttribute(k, String(v));
  parent.appendChild(n);
  return n;
}}

function showTip(ev, text) {{
  tip.textContent = text;
  tip.style.display = "block";
  tip.style.left = (ev.clientX + 12) + "px";
  tip.style.top = (ev.clientY + 12) + "px";
}}
function hideTip() {{ tip.style.display = "none"; }}

function mkMarkers() {{
  defs.innerHTML = "";
  const colors = {{ flow: "#475569", yes: "#059669", no: "#94a3b8", loop: "#7c3aed", call: "#2563eb", http: "#ea580c", err: "#dc2626" }};
  for (const [k, c] of Object.entries(colors)) {{
    const m = el("marker", {{ id: `arr_${{k}}`, viewBox: "0 0 10 10", refX: 8.5, refY: 5, markerWidth: 5.5, markerHeight: 5.5, orient: "auto" }}, defs);
    el("path", {{ d: "M 0 1.5 L 9 5 L 0 8.5 z", fill: c }}, m);
  }}
}}

function collectReachable(entryId) {{
  const visited = new Set();
  const queue = [entryId];
  while (queue.length) {{
    const fid = queue.shift();
    if (visited.has(fid)) continue;
    const fn = MODEL.functions[fid];
    if (!fn) continue;
    visited.add(fid);
    if (fn.httpTarget && MODEL.functions[fn.httpTarget] && !visited.has(fn.httpTarget)) {{
      queue.push(fn.httpTarget);
    }}
    const walk = (stmts) => {{
      for (const s of stmts || []) {{
        if (s.calleeId && MODEL.functions[s.calleeId] && !visited.has(s.calleeId)) queue.push(s.calleeId);
        if (s.kind === "call") {{
          let cur = s.value;
          while (cur && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(cur.kind)) cur = cur.arg;
          if (cur?.kind === "call") {{
            for (const a of cur.args || []) {{
              let ac = a.value;
              while (ac && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(ac.kind)) ac = ac.arg;
              const an = ac?.callee?.field || ac?.callee?.name;
              if (an) {{
                const match = Object.keys(MODEL.functions).find((k) => k === an || k.endsWith("." + an));
                if (match && !visited.has(match)) queue.push(match);
              }}
            }}
          }}
        }}
        if (s.closureBody) walk(s.closureBody);
        if (s.body) walk(s.body);
        if (s.then) walk(s.then);
        if (s.else) walk(s.else);
        if (s.try) walk(s.try);
        for (const ct of s.catches || []) {{
          if (ct.calleeId && MODEL.functions[ct.calleeId] && !visited.has(ct.calleeId)) queue.push(ct.calleeId);
          walk(ct.body);
        }}
        for (const cs of s.cases || []) walk(cs.body);
      }}
    }};
    walk(fn.body);
  }}
  return [...visited];
}}

function buildGraph() {{
  const reachable = collectReachable(MODEL.entry);
  const reachableSet = new Set(reachable);
  const fnMeta = {{}};
  const nodeMeta = {{}};
  const crossEdges = [];
  const fnEntryNode = {{}};
  const fnChildren = [];
  let eid = 0;

  function makeNode(localArr, id, kind, label, tipText, extra = {{}}) {{
    const short = trunc(label, kind === "cond" ? 28 : 30);
    const w = Math.min(250, Math.max(kind === "start" || kind === "end" ? 56 : 112, short.length * 6.8 + (kind === "cond" ? 42 : 28)));
    const h = kind === "start" || kind === "end" ? 28 : (kind === "cond" ? 40 : 30);
    nodeMeta[id] = {{ id, kind, label: short, tip: tipText, w, h, ...extra }};
    const nObj = {{ id, width: w, height: h }};
    if (kind === "start") {{
      nObj.layoutOptions = {{ "elk.layered.layering.layerConstraint": "FIRST" }};
    }}
    localArr.push(nObj);
    return id;
  }}

  function link(localEdges, fr, to, kind = "flow", label = "") {{
    if (!fr || !to || fr === to) return;
    eid += 1;
    const edge = {{ id: `e_${{eid}}`, sources: [fr], targets: [to], _kind: kind, _label: label }};
    if (label) {{
      edge.labels = [{{ text: label, width: Math.max(16, label.length * 5.6 + 6), height: 12 }}];
    }}
    localEdges.push(edge);
  }}

  function findArgCallee(expr) {{
    let cur = expr;
    while (cur && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(cur.kind)) cur = cur.arg;
    if (cur?.kind !== "call") return null;
    for (const a of cur.args || []) {{
      let ac = a.value;
      while (ac && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(ac.kind)) ac = ac.arg;
      const an = ac?.callee?.field || ac?.callee?.name;
      if (an) {{
        const hit = reachable.find((k) => k === an || k.endsWith("." + an));
        if (hit) return hit;
      }}
    }}
    return null;
  }}

  for (const fid of reachable) {{
    const fn = MODEL.functions[fid];
    const lNodes = [];
    const lEdges = [];
    let seq = 0;
    const nid = (p) => `${{fid}}::${{p}}_${{++seq}}`;
    const isPy = fn.lang === "python";
    const isHttp = Boolean(fn.http);

    const startLabel = fn.params?.length ? `${{splitWords(fn.name)}}(${{fn.params.slice(0, 2).map((p) => splitWords(p.name)).join(", ")}})` : splitWords(fn.name);
    const startId = makeNode(lNodes, nid("start"), "start", startLabel, `${{fid}} · L${{fn.line}}`, {{ fnId: fid }});
    fnEntryNode[fid] = startId;

    if (isHttp && fn.httpTarget && reachableSet.has(fn.httpTarget)) {{
      const reqId = makeNode(lNodes, nid("http"), "http", fn.http, `${{fid}} → ${{fn.http}}`, {{ fnId: fid }});
      link(lEdges, startId, reqId, "flow");
      crossEdges.push({{ id: `x_${{++eid}}`, sources: [reqId], targets: [fn.httpTarget], _kind: "http", _label: fn.http }});
      fnMeta[fid] = {{ id: fid, label: `${{splitWords(fn.name)}} · ${{fn.http}}`, isPy, isHttp }};
      fnChildren.push({{
        id: fid,
        layoutOptions: {{
          "elk.algorithm": "layered",
          "elk.direction": "DOWN",
          "elk.padding": "[top=32,left=14,bottom=14,right=14]",
          "elk.spacing.nodeNode": "18",
          "elk.layered.spacing.nodeNodeBetweenLayers": "24",
          "elk.edgeRouting": "ORTHOGONAL",
        }},
        children: lNodes,
        edges: lEdges,
      }});
      continue;
    }}

    function walkStmts(stmts, incoming) {{
      let tails = incoming;
      for (const s of stmts || []) {{
        const join = (toId, k = "flow", lbl = "") => {{
          for (const t of tails) link(lEdges, t.id, toId, t.kind || k, t.label || lbl);
        }};

        if (s.kind === "bind" || s.kind === "assign") {{
          const txt = `${{splitWords(s.name)}} = ${{fmtExpr(s.value)}}`;
          const id = makeNode(lNodes, nid("st"), s.kind === "assign" ? "write" : "step", txt, `${{fid}} L${{s.line}}: ${{txt}}`, {{ fnId: fid }});
          join(id);
          if (s.calleeId && reachableSet.has(s.calleeId) && s.calleeId !== fid) {{
            crossEdges.push({{ id: `x_${{++eid}}`, sources: [id], targets: [s.calleeId], _kind: MODEL.functions[s.calleeId].http ? "http" : "call", _label: "" }});
          }}
          tails = s.closureBody?.length ? walkStmts(s.closureBody, [{{ id, kind: "flow" }}]) : [{{ id, kind: "flow" }}];
          continue;
        }}
        if (s.kind === "call") {{
          const argFn = findArgCallee(s.value);
          const txt = s.calleeId ? splitWords(MODEL.functions[s.calleeId]?.name || s.calleeId) : fmtExpr(s.value);
          const id = makeNode(lNodes, nid("cl"), s.calleeId ? "call" : "step", txt, `${{fid}} L${{s.line}}: ${{fmtExpr(s.value)}}`, {{ fnId: fid }});
          join(id);
          if (argFn && argFn !== fid && argFn !== s.calleeId) {{
            crossEdges.push({{ id: `x_${{++eid}}`, sources: [id], targets: [argFn], _kind: "call", _label: "" }});
          }}
          if (s.calleeId && reachableSet.has(s.calleeId) && s.calleeId !== fid) {{
            crossEdges.push({{ id: `x_${{++eid}}`, sources: [id], targets: [s.calleeId], _kind: MODEL.functions[s.calleeId].http ? "http" : "call", _label: "" }});
          }}
          tails = s.closureBody?.length ? walkStmts(s.closureBody, [{{ id, kind: "flow" }}]) : [{{ id, kind: "flow" }}];
          continue;
        }}
        if (s.kind === "return") {{
          const txt = s.value ? `return ${{fmtExpr(s.value)}}` : "return";
          const id = makeNode(lNodes, nid("ret"), "end", txt, `${{fid}} L${{s.line}}: ${{txt}}`, {{ fnId: fid }});
          join(id);
          if (s.calleeId && reachableSet.has(s.calleeId) && s.calleeId !== fid) {{
            crossEdges.push({{ id: `x_${{++eid}}`, sources: [id], targets: [s.calleeId], _kind: MODEL.functions[s.calleeId].http ? "http" : "call", _label: "" }});
          }}
          tails = [];
          continue;
        }}
        if (s.kind === "throw") {{
          const txt = `throw ${{fmtExpr(s.value)}}`;
          const id = makeNode(lNodes, nid("err"), "err", txt, `${{fid}} L${{s.line}}: ${{txt}}`, {{ fnId: fid }});
          join(id, "err");
          tails = [];
          continue;
        }}
        if (s.kind === "flow_end") {{
          const id = makeNode(lNodes, nid("br"), "end", s.name, `${{fid}} L${{s.line}}`, {{ fnId: fid }});
          join(id);
          tails = [];
          continue;
        }}
        if (s.kind === "if") {{
          const cid = makeNode(lNodes, nid("if"), "cond", fmtExpr(s.cond), `${{fid}} L${{s.line}}: if ${{fmtExpr(s.cond)}}`, {{ fnId: fid }});
          join(cid);
          const tTails = walkStmts(s.then, [{{ id: cid, kind: "yes", label: "yes" }}]);
          const eTails = s.else?.length ? walkStmts(s.else, [{{ id: cid, kind: "no", label: "no" }}]) : [{{ id: cid, kind: "no", label: "no" }}];
          tails = [...tTails, ...eTails];
          continue;
        }}
        if (s.kind === "guard") {{
          const cid = makeNode(lNodes, nid("gd"), "cond", fmtExpr(s.cond), `${{fid}} L${{s.line}}: guard ${{fmtExpr(s.cond)}}`, {{ fnId: fid }});
          join(cid);
          walkStmts(s.else, [{{ id: cid, kind: "no", label: "else" }}]);
          tails = [{{ id: cid, kind: "yes", label: "ok" }}];
          continue;
        }}
        if (s.kind === "switch") {{
          const cid = makeNode(lNodes, nid("sw"), "cond", fmtExpr(s.subject), `${{fid}} L${{s.line}}: switch ${{fmtExpr(s.subject)}}`, {{ fnId: fid }});
          join(cid);
          const next = [];
          for (const cs of s.cases || []) {{
            const ct = walkStmts(cs.body, [{{ id: cid, kind: "flow", label: splitWords(cs.label) }}]);
            next.push(...ct);
          }}
          tails = next.length ? next : [{{ id: cid, kind: "flow" }}];
          continue;
        }}
        if (s.kind === "for") {{
          const lid = makeNode(lNodes, nid("for"), "cond", `for ${{splitWords(s.var)}} in ${{fmtExpr(s.iter)}}`, `${{fid}} L${{s.line}}`, {{ fnId: fid }});
          join(lid);
          const bt = walkStmts(s.body, [{{ id: lid, kind: "yes", label: "item" }}]);
          for (const t of bt) link(lEdges, t.id, lid, "loop", "");
          tails = [{{ id: lid, kind: "no", label: "done" }}];
          continue;
        }}
        if (s.kind === "while") {{
          const lid = makeNode(lNodes, nid("wh"), "cond", fmtExpr(s.cond), `${{fid}} L${{s.line}}: while`, {{ fnId: fid }});
          join(lid);
          const bt = walkStmts(s.body, [{{ id: lid, kind: "yes", label: "loop" }}]);
          for (const t of bt) link(lEdges, t.id, lid, "loop", "");
          tails = [{{ id: lid, kind: "no", label: "done" }}];
          continue;
        }}
        if (s.kind === "try") {{
          const tryTails = walkStmts(s.try, tails);
          const out = [...tryTails];
          const errSrc = tails[0]?.id || startId;
          for (const ct of s.catches || []) {{
            const rawWhere = ct.where ? fmtExpr(ct.where) : "";
            const cid = makeNode(lNodes, nid("cat"), "err", rawWhere || "catch error", `${{fid}} L${{ct.line}}`, {{ fnId: fid }});
            link(lEdges, errSrc, cid, "err", "err");
            if (ct.calleeId && reachableSet.has(ct.calleeId) && ct.calleeId !== fid) {{
              crossEdges.push({{ id: `x_${{++eid}}`, sources: [cid], targets: [ct.calleeId], _kind: "call", _label: "" }});
            }}
            out.push(...walkStmts(ct.body, [{{ id: cid, kind: "err" }}]));
          }}
          tails = out;
          continue;
        }}
        if (s.kind === "defer" || s.kind === "local_fn") {{
          const lbl = s.kind === "defer" ? "defer" : splitWords(s.name);
          const did = makeNode(lNodes, nid("def"), "step", lbl, `${{fid}} L${{s.line}}`, {{ fnId: fid }});
          join(did);
          walkStmts(s.body, [{{ id: did, kind: "flow" }}]);
          tails = [{{ id: did, kind: "flow" }}];
        }}
      }}
      return tails;
    }}

    const endTails = walkStmts(fn.body, [{{ id: startId, kind: "flow" }}]);
    if (endTails.length) {{
      const exitId = makeNode(lNodes, nid("end"), "end", "done", `${{fid}} exit`, {{ fnId: fid }});
      for (const t of endTails) link(lEdges, t.id, exitId, t.kind || "flow", t.label || "");
    }}

    const fnTitle = fn.name.startsWith("_") ? `_${{splitWords(fn.name)}}` : splitWords(fn.name);
    fnMeta[fid] = {{ id: fid, label: fnTitle, owner: fn.owner, isPy, isHttp }};
    fnChildren.push({{
      id: fid,
      layoutOptions: {{
        "elk.algorithm": "layered",
        "elk.direction": "DOWN",
        "elk.padding": "[top=32,left=16,bottom=16,right=16]",
        "elk.spacing.nodeNode": "18",
        "elk.layered.spacing.nodeNodeBetweenLayers": "24",
        "elk.edgeRouting": "ORTHOGONAL",
        "elk.separateConnectedComponents": "false",
      }},
      children: lNodes,
      edges: lEdges,
    }});
  }}

  const dedup = new Set();
  const cleanCross = [];
  for (const e of crossEdges) {{
    const k = `${{e.sources[0]}}->${{e.targets[0]}}`;
    if (dedup.has(k)) continue;
    dedup.add(k);
    if (nodeMeta[e.sources[0]] && fnMeta[e.targets[0]]) {{
      cleanCross.push(e);
    }}
  }}

  return {{
    graph: {{
      id: "root",
      layoutOptions: {{
        "elk.algorithm": "layered",
        "elk.direction": "DOWN",
        "elk.hierarchyHandling": "INCLUDE_CHILDREN",
        "elk.aspectRatio": "1.6",
        "elk.spacing.nodeNode": "28",
        "elk.layered.spacing.nodeNodeBetweenLayers": "48",
        "elk.spacing.edgeNode": "16",
        "elk.spacing.edgeEdge": "10",
        "elk.edgeRouting": "ORTHOGONAL",
      }},
      children: fnChildren,
      edges: cleanCross,
    }},
    fnMeta,
    nodeMeta,
  }};
}}

let bounds = {{ minX: 0, minY: 0, maxX: 1200, maxY: 800 }};
let pan = {{ x: 40, y: 60, k: 0.5 }};

function collect(node, ox, oy, boxes, edges) {{
  const x = (node.x || 0) + ox;
  const y = (node.y || 0) + oy;
  if (node.id !== "root") {{
    boxes.push({{ id: node.id, x, y, w: node.width || 0, h: node.height || 0, isGroup: Boolean(node.children?.length) }});
  }}
  const cx = node.id === "root" ? 0 : x;
  const cy = node.id === "root" ? 0 : y;
  for (const e of node.edges || []) edges.push({{ e, ox: cx, oy: cy }});
  for (const c of node.children || []) collect(c, cx, cy, boxes, edges);
}}

function verifyAndPaint(laid, fnMeta, nodeMeta) {{
  world.innerHTML = "";
  mkMarkers();
  const boxes = [];
  const edges = [];
  collect(laid, 0, 0, boxes, edges);

  const boxIds = new Set(boxes.map((b) => b.id));
  let dangling = 0;
  for (const {{ e }} of edges) {{
    if (!boxIds.has(e.sources[0]) || !boxIds.has(e.targets[0])) dangling += 1;
  }}

  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const b of boxes) {{
    minX = Math.min(minX, b.x);
    minY = Math.min(minY, b.y);
    maxX = Math.max(maxX, b.x + b.w);
    maxY = Math.max(maxY, b.y + b.h);
  }}
  bounds = {{ minX, minY, maxX, maxY }};

  const gGroup = el("g", {{}});
  const gCross = el("g", {{}});
  const gEdges = el("g", {{}});
  const gNodes = el("g", {{}});

  const adj = new Map();
  for (const {{ e }} of edges) {{
    const s = e.sources[0];
    const t = e.targets[0];
    if (!adj.has(s)) adj.set(s, new Set());
    if (!adj.has(t)) adj.set(t, new Set());
    adj.get(s).add(t);
    adj.get(t).add(s);
  }}

  for (const b of boxes) {{
    if (!b.isGroup) continue;
    const m = fnMeta[b.id] || {{ label: b.id }};
    const stroke = m.isHttp ? "#fb923c" : (m.isPy ? "#fdba74" : "#cbd5e1");
    const fill = m.isPy ? "rgba(255,247,237,0.78)" : "rgba(255,255,255,0.90)";
    el("rect", {{ x: b.x, y: b.y, width: b.w, height: b.h, rx: 10, fill, stroke, "stroke-width": 1.5 }}, gGroup);
    el("text", {{ x: b.x + 12, y: b.y + 19, "font-size": 11.5, "font-weight": 700, fill: m.isPy ? "#9a3412" : "#0f172a" }}, gGroup).textContent = `${{m.owner ? m.owner + " · " : ""}}${{m.label}}`;
  }}

  for (const {{ e, ox, oy }} of edges) {{
    const sec = e.sections?.[0];
    if (!sec) continue;
    const pts = [sec.startPoint, ...(sec.bendPoints || []), sec.endPoint].map((p) => [p.x + ox, p.y + oy]);
    const d = pts.map((p, i) => `${{i === 0 ? "M" : "L"}} ${{p[0].toFixed(1)}} ${{p[1].toFixed(1)}}`).join(" ");
    const kind = e._kind || "flow";
    const layer = (kind === "call" || kind === "http") ? gCross : gEdges;
    el("path", {{
      d, class: `edge kind-${{kind}}`, "marker-end": `url(#arr_${{kind}})`,
      "data-from": e.sources[0], "data-to": e.targets[0],
    }}, layer);
    if (e._label) {{
      const lbl = e.labels?.[0];
      const lx = lbl?.x !== undefined ? lbl.x + ox + (lbl.width || 0) / 2 : pts[Math.floor(pts.length / 2)][0];
      const ly = lbl?.y !== undefined ? lbl.y + oy + (lbl.height || 10) * 0.78 : pts[Math.floor(pts.length / 2)][1] - 4;
      el("text", {{
        x: lx, y: ly, "text-anchor": "middle", class: "edge-lbl",
        fill: kind === "yes" ? "#059669" : kind === "err" ? "#dc2626" : kind === "http" ? "#ea580c" : "#475569",
      }}, layer).textContent = e._label;
    }}
  }}

  for (const b of boxes) {{
    if (b.isGroup) continue;
    const m = nodeMeta[b.id];
    if (!m) continue;
    const g = el("g", {{ class: "node", "data-id": b.id }}, gNodes);
    const fill = m.kind === "cond" ? "#111827" : m.kind === "err" ? "#fef2f2" : m.kind === "http" ? "#fff7ed" : m.kind === "start" ? "#0f172a" : m.kind === "end" ? "#ecfdf5" : m.kind === "call" ? "#eff6ff" : "#ffffff";
    const stroke = m.kind === "cond" ? "#111827" : m.kind === "err" ? "#dc2626" : m.kind === "http" ? "#ea580c" : m.kind === "start" ? "#0f172a" : m.kind === "end" ? "#059669" : m.kind === "call" ? "#2563eb" : "#94a3b8";
    const textCol = (m.kind === "cond" || m.kind === "start") ? "#ffffff" : m.kind === "err" ? "#dc2626" : m.kind === "http" ? "#9a3412" : m.kind === "end" ? "#065f46" : "#0f172a";
    const rx = (m.kind === "start" || m.kind === "end") ? b.h / 2 : (m.kind === "cond" ? 6 : 8);
    el("rect", {{ x: b.x, y: b.y, width: b.w, height: b.h, rx, fill, stroke, "stroke-width": 1.5 }}, g);
    el("text", {{ x: b.x + b.w / 2, y: b.y + b.h / 2 + 4, "text-anchor": "middle", "font-size": 10.6, "font-weight": m.kind === "call" || m.kind === "cond" ? 700 : 600, fill: textCol }}, g).textContent = m.label;

    g.onmouseenter = (ev) => {{
      const rel = new Set([b.id, ...(adj.get(b.id) || [])]);
      gNodes.querySelectorAll(".node").forEach((n) => n.classList.toggle("dim", !rel.has(n.dataset.id)));
      world.querySelectorAll(".edge").forEach((p) => {{
        const hit = p.dataset.from === b.id || p.dataset.to === b.id;
        p.classList.toggle("hi", hit);
        p.classList.toggle("dim", !hit);
      }});
      showTip(ev, m.tip);
    }};
    g.onmouseleave = () => {{
      gNodes.querySelectorAll(".node").forEach((n) => n.classList.remove("dim"));
      world.querySelectorAll(".edge").forEach((p) => p.classList.remove("dim", "hi"));
      hideTip();
    }};
  }}

  const stats = {{ functions: Object.keys(fnMeta).length, nodes: boxes.filter((b) => !b.isGroup).length, edges: edges.length, dangling, bounds }};
  window.__ELK_STATS__ = stats;
  const v = document.getElementById("verify");
  v.textContent = `${{stats.functions}} fn · ${{stats.edges}} edges · ${{dangling}} dangling`;
  v.className = dangling === 0 ? "ok" : "bad";
}}

function applyPan() {{
  world.setAttribute("transform", `translate(${{pan.x}}, ${{pan.y}}) scale(${{pan.k}})`);
}}
function fit() {{
  const bw = Math.max(200, bounds.maxX - bounds.minX);
  const bh = Math.max(200, bounds.maxY - bounds.minY);
  const pad = 54;
  const k = Math.min(1.0, Math.max(0.05, Math.min((window.innerWidth - pad * 2) / bw, (window.innerHeight - pad * 2) / bh)));
  pan = {{ x: pad + (window.innerWidth - pad * 2 - bw * k) / 2 - bounds.minX * k, y: pad + (window.innerHeight - pad * 2 - bh * k) / 2 - bounds.minY * k, k }};
  applyPan();
}}

let drag = null;
stage.onmousedown = (e) => {{ drag = {{ sx: e.clientX - pan.x, sy: e.clientY - pan.y }}; stage.classList.add("panning"); }};
window.onmousemove = (e) => {{ if (!drag) return; pan.x = e.clientX - drag.sx; pan.y = e.clientY - drag.sy; applyPan(); }};
window.onmouseup = () => {{ drag = null; stage.classList.remove("panning"); }};
stage.addEventListener("wheel", (e) => {{
  e.preventDefault();
  if (e.ctrlKey || e.metaKey) {{
    const f = Math.exp(-e.deltaY * 0.008);
    const nk = Math.min(3.0, Math.max(0.04, pan.k * f));
    const r = nk / pan.k;
    pan.x = e.clientX - (e.clientX - pan.x) * r;
    pan.y = e.clientY - (e.clientY - pan.y) * r;
    pan.k = nk;
  }} else {{
    pan.x -= e.deltaX;
    pan.y -= e.deltaY;
  }}
  applyPan();
}}, {{ passive: false }});
document.getElementById("btnFit").onclick = fit;

(async () => {{
  const built = buildGraph();
  const laid = await elk.layout(built.graph);
  verifyAndPaint(laid, built.fnMeta, built.nodeMeta);
  fit();
}})();
</script>
</body>
</html>
"""
