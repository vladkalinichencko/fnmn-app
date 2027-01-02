"""Minimal full-viewport ELK orthogonal block diagram viewer."""

from __future__ import annotations

import json
from typing import Any


def render_diagram_html(model: dict[str, Any], *, local_elk: bool = True) -> str:
    payload = json.dumps(model, ensure_ascii=False).replace("</", "<\\/")
    elk_script = (
        '<script src="./elk.bundled.js"></script>'
        if local_elk
        else '<script src="https://cdn.jsdelivr.net/npm/elkjs@0.9.3/lib/elk.bundled.js"></script>'
    )
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>REED · Block Diagram</title>
{elk_script}
<style>
  :root {{
    color-scheme: light dark;
    --bg: light-dark(#f4f5f7, #0f1117);
    --dot: light-dark(#dcdfe6, #1f2430);
    --surface: light-dark(#ffffff, #181c26);
    --cluster-bg: light-dark(rgba(255,255,255,0.72), rgba(24,28,38,0.56));
    --text: light-dark(#181b20, #e6e8ee);
    --muted: light-dark(#646b78, #8c95a6);
    --border: light-dark(#cbd0d9, #363e52);
    --edge: light-dark(#647084, #7e8aa0);
    --accent: light-dark(#2563eb, #60a5fa);
    --down: light-dark(#0f766e, #2dd4bf);
    --io: light-dark(#0f766e, #2dd4bf);
    --branch: light-dark(#b45309, #fbbf24);
    --loop: light-dark(#6d28d9, #a78bfa);
    --err: light-dark(#dc2626, #f87171);
    --http: light-dark(#ea580c, #fb923c);
    --label-bg: light-dark(rgba(244,245,247,0.94), rgba(15,17,23,0.94));
    --code-bg: light-dark(#f8f9fb, #11141c);
  }}
  * {{ box-sizing: border-box; }}
  html, body {{
    margin: 0; height: 100%; overflow: hidden;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
    background: var(--bg); color: var(--text);
    user-select: none;
  }}
  #stage {{
    position: fixed; inset: 0; overflow: hidden; cursor: grab;
    background-image: radial-gradient(var(--dot) 1px, transparent 1px);
    background-size: 22px 22px;
  }}
  #stage.panning {{ cursor: grabbing; }}
  #world {{
    position: absolute; top: 0; left: 0;
    transform-origin: 0 0;
  }}
  svg#edges {{
    position: absolute; top: 0; left: 0; z-index: 2;
    overflow: visible; pointer-events: none;
  }}
  #clusters {{ position: relative; z-index: 1; }}
  #nodes {{ position: relative; z-index: 3; }}
  #edgeLabels {{ position: relative; z-index: 4; }}
  .hud {{
    position: fixed; top: 12px; left: 12px; right: 12px; z-index: 20;
    display: flex; align-items: center; gap: 8px; pointer-events: none;
  }}
  .hud > * {{ pointer-events: auto; }}
  .pill {{
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 8px; height: 32px; padding: 0 10px;
    display: inline-flex; align-items: center; gap: 6px;
    font-size: 12px; color: var(--text);
    box-shadow: 0 1px 3px rgba(0,0,0,0.06);
  }}
  select.pill, button.pill {{ cursor: pointer; font-family: inherit; }}
  button.pill:hover {{ border-color: var(--accent); }}
  input.search {{
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 8px; height: 32px; width: 220px; padding: 0 10px;
    font-size: 12px; color: var(--text); outline: none;
  }}
  input.search:focus {{ border-color: var(--accent); }}
  .results {{
    position: fixed; top: 50px; left: 12px; z-index: 30;
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 8px; max-height: 320px; width: 340px;
    overflow-y: auto; display: none;
    box-shadow: 0 8px 24px rgba(0,0,0,0.14);
  }}
  .results.open {{ display: block; }}
  .res-item {{
    padding: 7px 10px; font-size: 12px; cursor: pointer;
    display: flex; justify-content: space-between; gap: 8px;
    border-bottom: 1px solid light-dark(#eef0f3, #232836);
  }}
  .res-item:hover {{ background: light-dark(#f1f5f9, #222736); }}
  .res-mod {{ color: var(--muted); font-size: 11px; font-family: ui-monospace, Menlo, monospace; }}
  .spacer {{ flex: 1; }}
  .crumb-btn {{
    background: none; border: none; color: var(--text); cursor: pointer;
    font-size: 12px; font-weight: 600; padding: 2px 4px; border-radius: 4px;
  }}
  .crumb-btn:hover {{ color: var(--accent); }}
  .crumb-sep {{ color: var(--muted); }}

  .cluster {{
    position: absolute;
    border: 1.5px solid var(--border);
    border-radius: 12px;
    background: var(--cluster-bg);
    transition: opacity 0.14s;
  }}
  .cluster.expanded-call {{
    border-style: dashed;
    border-color: var(--accent);
  }}
  .cluster.http-call {{
    border-style: dashed;
    border-color: var(--http);
  }}
  .cluster.server-band {{
    border-color: light-dark(#fed7aa, #7c2d12);
    background: light-dark(rgba(255,247,237,0.75), rgba(67,20,7,0.22));
  }}
  .cluster-head {{
    position: absolute; top: 8px; left: 12px; right: 12px;
    display: flex; align-items: center; justify-content: space-between; gap: 8px;
    font-size: 11px; font-weight: 700; color: var(--muted);
    letter-spacing: 0.02em; white-space: nowrap; overflow: hidden;
  }}
  .cluster-head span:first-child {{ overflow: hidden; text-overflow: ellipsis; }}
  .cluster-head.clickable {{ cursor: pointer; color: var(--accent); }}
  .cluster.http-call .cluster-head.clickable {{ color: var(--http); }}

  .node {{
    position: absolute;
    background: var(--surface);
    border: 1.5px solid var(--border);
    border-radius: 8px;
    padding: 7px 10px;
    display: flex; flex-direction: column; justify-content: center;
    cursor: pointer;
    transition: border-color 0.12s, opacity 0.14s, box-shadow 0.12s;
  }}
  .node:hover {{
    border-color: var(--accent);
    box-shadow: 0 2px 10px rgba(37,99,235,0.12);
  }}
  .node.dim {{ opacity: 0.22; }}
  .node.hi-up {{ border-color: var(--accent); }}
  .node.hi-down {{ border-color: var(--down); }}
  .node.kind-module {{ text-align: center; padding: 8px 12px; }}
  .node.kind-call {{ border-left: 3px solid var(--accent); }}
  .node.kind-branch {{ border-left: 3px solid var(--branch); border-radius: 4px; }}
  .node.kind-loop {{ border-left: 3px solid var(--loop); }}
  .node.kind-io {{ border-left: 3px solid var(--io); border-radius: 16px; }}
  .node.kind-io.io-ERR {{ border-left-color: var(--err); }}
  .node.kind-io.io-NET {{ border-left-color: var(--http); }}
  .node.kind-compute {{ border-style: dotted; }}
  .node-row {{
    display: flex; align-items: center; justify-content: space-between; gap: 6px;
    width: 100%;
  }}
  .node-title {{
    font-size: 12px; font-weight: 600; line-height: 1.25;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }}
  .node.kind-module .node-title {{ width: 100%; text-align: center; font-size: 13px; }}
  .badge {{
    font-size: 10px; font-family: ui-monospace, Menlo, monospace;
    color: var(--muted); flex: 0 0 auto;
    padding: 1px 5px; border-radius: 99px;
    border: 1px solid var(--border);
  }}
  .badge.exp {{ color: var(--accent); border-color: var(--accent); }}
  .badge.io {{ color: var(--io); border-color: var(--io); }}
  .badge.io-ERR {{ color: var(--err); border-color: var(--err); }}
  .badge.io-NET {{ color: var(--http); border-color: var(--http); }}
  .node-sub {{
    font-size: 10px; color: var(--muted); margin-top: 2px;
    font-family: ui-monospace, Menlo, monospace;
  }}
  .snippet {{
    margin: 6px 0 0; padding: 6px 8px;
    background: var(--code-bg); border-radius: 5px;
    border: 1px solid var(--border);
    font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    font-size: 10.5px; line-height: 1.4;
    white-space: pre; overflow-x: auto; user-select: text;
    color: var(--text);
  }}
  .edge-path {{
    fill: none; stroke: var(--edge); stroke-width: 1.4;
    stroke-linecap: round; stroke-linejoin: round;
    transition: opacity 0.14s, stroke-width 0.12s;
  }}
  .edge-path.kind-error {{ stroke: var(--err); stroke-dasharray: 5 3; }}
  .edge-path.kind-loop {{ stroke: var(--loop); stroke-dasharray: 4 3; }}
  .edge-path.kind-async {{ stroke-dasharray: 5 3; }}
  .edge-path.kind-http {{ stroke: var(--http); stroke-width: 2; stroke-dasharray: 6 3; }}
  body.mode-system .edge-path.kind-flow {{ opacity: 0; }}
  body.mode-system .edge-path.kind-flow.hi-up {{ opacity: 0.9; stroke: var(--accent); stroke-width: 1.8; }}
  body.mode-system .edge-path.kind-flow.hi-down {{ opacity: 0.9; stroke: var(--down); stroke-width: 1.8; }}
  .edge-path.dim {{ opacity: 0.12; }}
  .edge-path.hi {{ stroke: var(--accent); stroke-width: 2.2; opacity: 1; }}
  .edge-label {{
    position: absolute; font-size: 10px; font-weight: 600;
    color: var(--muted); background: var(--label-bg);
    padding: 1px 5px; border-radius: 3px;
    pointer-events: none; transform: translate(-50%, -50%);
    white-space: nowrap;
  }}
  .edge-label.kind-error {{ color: var(--err); }}
  .edge-label.kind-http {{ color: var(--http); }}
</style>
</head>
<body>
<div class="hud">
  <div class="pill" id="crumbs"></div>
  <select class="pill" id="picker" aria-label="View"></select>
  <input class="search" id="search" placeholder="Search symbol (/)…" autocomplete="off" />
  <div class="spacer"></div>
  <button class="pill" id="btnCollapse" title="Collapse expanded blocks">Collapse</button>
  <button class="pill" id="btnFit" title="Fit to screen (F)">Fit</button>
</div>
<div class="results" id="results"></div>
<div id="stage">
  <div id="world">
    <svg id="edges"></svg>
    <div id="clusters"></div>
    <div id="nodes"></div>
    <div id="edgeLabels"></div>
  </div>
</div>

<script id="model-data" type="application/json">{payload}</script>
<script>
const MODEL = JSON.parse(document.getElementById("model-data").textContent);
const elk = new ELK();

const state = {{
  mode: "system",
  targetId: "system",
  expandedCalls: new Set(),
  openSnippets: new Set(),
  pan: {{ x: 40, y: 64, k: 1 }},
  bounds: {{ x: 0, y: 0, w: 900, h: 600 }},
}};

const stage = document.getElementById("stage");
const world = document.getElementById("world");
const svgEdges = document.getElementById("edges");
const elClusters = document.getElementById("clusters");
const elNodes = document.getElementById("nodes");
const elLabels = document.getElementById("edgeLabels");
const picker = document.getElementById("picker");
const crumbs = document.getElementById("crumbs");
const searchInput = document.getElementById("search");
const resultsBox = document.getElementById("results");

function applyTransform() {{
  world.style.transform = `translate(${{state.pan.x}}px, ${{state.pan.y}}px) scale(${{state.pan.k}})`;
}}

function populatePicker() {{
  picker.innerHTML = "";
  const optSys = document.createElement("option");
  optSys.value = "system::system";
  optSys.textContent = "System";
  picker.appendChild(optSys);

  const grpFlows = document.createElement("optgroup");
  grpFlows.label = "Flows";
  for (const fid of MODEL.featured) {{
    const f = MODEL.flows[fid];
    if (!f) continue;
    const o = document.createElement("option");
    o.value = `flow::${{fid}}`;
    o.textContent = `${{fid.replace(/^py:/, "")}} (${{f.nodes.length}})`;
    grpFlows.appendChild(o);
  }}
  picker.appendChild(grpFlows);

  const grpMods = document.createElement("optgroup");
  grpMods.label = "Modules";
  for (const n of MODEL.system.nodes.filter((x) => x.kind === "module")) {{
    const o = document.createElement("option");
    o.value = `module::${{n.module}}`;
    o.textContent = `${{n.label}} (${{n.fn_count}})`;
    grpMods.appendChild(o);
  }}
  picker.appendChild(grpMods);
}}

function renderCrumbs() {{
  crumbs.innerHTML = "";
  const trail = [{{ mode: "system", targetId: "system", label: "REED" }}];
  if (state.mode === "module") {{
    trail.push({{ mode: "module", targetId: state.targetId, label: state.targetId.replace(/^py:/, "") }});
  }} else if (state.mode === "flow") {{
    const f = MODEL.flows[state.targetId];
    if (f) {{
      trail.push({{ mode: "module", targetId: f.module, label: f.module.replace(/^py:/, "") }});
      trail.push({{ mode: "flow", targetId: state.targetId, label: state.targetId.replace(/^py:/, "") }});
    }}
  }}
  trail.forEach((item, idx) => {{
    if (idx > 0) {{
      const sep = document.createElement("span");
      sep.className = "crumb-sep";
      sep.textContent = "›";
      crumbs.appendChild(sep);
    }}
    const btn = document.createElement("button");
    btn.className = "crumb-btn";
    btn.textContent = item.label;
    btn.onclick = () => navigate(item.mode, item.targetId);
    crumbs.appendChild(btn);
  }});
}}

function measureBox(node) {{
  const titleLen = (node.label || "").length;
  const extra = (node.expandable ? 46 : 0) + (node.io ? 40 : 0);
  const openSnip = state.openSnippets.has(node.id) && node.snippet;
  if (openSnip) {{
    const lines = node.snippet.split("\\n").slice(0, 14);
    const maxLine = Math.max(titleLen, ...lines.map((l) => l.length));
    return {{
      width: Math.min(460, Math.max(240, maxLine * 6.8 + 32)),
      height: 44 + lines.length * 15 + 16,
    }};
  }}
  if (node.kind === "module") {{
    return {{ width: Math.max(114, titleLen * 8.4 + 28), height: 48 }};
  }}
  return {{
    width: Math.min(310, Math.max(132, titleLen * 7.2 + 30 + extra)),
    height: node.sub ? 46 : 36,
  }};
}}

function svgDefs() {{
  return `
    <defs>
      <marker id="arr" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
        <path d="M 1 2 L 9 5 L 1 8 z" fill="var(--edge)" />
      </marker>
      <marker id="arr-err" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
        <path d="M 1 2 L 9 5 L 1 8 z" fill="var(--err)" />
      </marker>
      <marker id="arr-http" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
        <path d="M 1 2 L 9 5 L 1 8 z" fill="var(--http)" />
      </marker>
      <marker id="arr-hi" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
        <path d="M 1 2 L 9 5 L 1 8 z" fill="var(--accent)" />
      </marker>
      <marker id="arr-down" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
        <path d="M 1 2 L 9 5 L 1 8 z" fill="var(--down)" />
      </marker>
    </defs>`;
}}

// Clean fixed-band System layout: fits 100% on one screen at readable size, zero wire spaghetti.
function renderSystemView(shouldFit) {{
  elClusters.innerHTML = "";
  elNodes.innerHTML = "";
  elLabels.innerHTML = "";
  svgEdges.innerHTML = svgDefs();

  const bandOrder = ["layer:4", "layer:3", "layer:2", "layer:1", "layer:0", "layer:server"];
  const bandMeta = Object.fromEntries(MODEL.system.nodes.filter((n) => n.kind === "cluster").map((n) => [n.id, n]));
  const modsByBand = new Map();
  for (const bid of bandOrder) modsByBand.set(bid, []);
  for (const n of MODEL.system.nodes) {{
    if (n.kind === "module" && modsByBand.has(n.parent)) {{
      modsByBand.get(n.parent).push(n);
    }}
  }}

  const GAP_X = 14;
  const PAD_X = 18;
  const BAND_H = 88;
  const BAND_GAP = 22;
  const SERVER_EXTRA_GAP = 34;

  // Measure each band width
  const rowWidths = bandOrder.map((bid) => {{
    const mods = modsByBand.get(bid) || [];
    const totalW = mods.reduce((acc, m) => acc + measureBox(m).width, 0) + Math.max(0, mods.length - 1) * GAP_X;
    return totalW + PAD_X * 2;
  }});
  const maxBandW = Math.max(...rowWidths, 760);

  const pos = {{}};
  let curY = 0;

  for (const bid of bandOrder) {{
    const mods = modsByBand.get(bid) || [];
    if (!mods.length) continue;
    if (bid === "layer:server") curY += SERVER_EXTRA_GAP;

    const bandDiv = document.createElement("div");
    bandDiv.className = "cluster" + (bid === "layer:server" ? " server-band" : "");
    bandDiv.style.left = "0px";
    bandDiv.style.top = curY + "px";
    bandDiv.style.width = maxBandW + "px";
    bandDiv.style.height = BAND_H + "px";
    bandDiv.innerHTML = `<div class="cluster-head"><span>${{esc(bandMeta[bid]?.label || bid)}}</span></div>`;
    elClusters.appendChild(bandDiv);

    const rowW = mods.reduce((acc, m) => acc + measureBox(m).width, 0) + Math.max(0, mods.length - 1) * GAP_X;
    let curX = (maxBandW - rowW) / 2;

    for (const m of mods) {{
      const box = measureBox(m);
      const y = curY + 28;
      pos[m.id] = {{ x: curX, y, w: box.width, h: box.height }};
      const div = document.createElement("div");
      div.className = "node kind-module";
      div.dataset.id = m.id;
      div.style.left = curX + "px";
      div.style.top = y + "px";
      div.style.width = box.width + "px";
      div.style.height = box.height + "px";
      div.innerHTML = `<div class="node-row"><span class="node-title">${{esc(m.label)}}</span></div><div class="node-sub">${{m.entries.length}} flows</div>`;
      div.onclick = (ev) => {{ ev.stopPropagation(); navigate("module", m.module); }};
      elNodes.appendChild(div);
      curX += box.width + GAP_X;
    }}

    curY += BAND_H + BAND_GAP;
  }}

  const outMap = new Map();
  const inMap = new Map();
  for (const e of MODEL.system.edges) {{
    const a = pos[e.from];
    const b = pos[e.to];
    if (!a || !b) continue;
    if (!outMap.has(e.from)) outMap.set(e.from, new Set());
    if (!inMap.has(e.to)) inMap.set(e.to, new Set());
    outMap.get(e.from).add(e.to);
    inMap.get(e.to).add(e.from);

    const sx = a.x + a.w / 2;
    const sy = a.y < b.y ? a.y + a.h : a.y;
    const tx = b.x + b.w / 2;
    const ty = a.y < b.y ? b.y : b.y + b.h;
    const dy = Math.max(24, Math.abs(ty - sy) * 0.45);
    const c1y = a.y < b.y ? sy + dy : sy - dy;
    const c2y = a.y < b.y ? ty - dy : ty + dy;
    const d = `M ${{sx.toFixed(1)}} ${{sy.toFixed(1)}} C ${{sx.toFixed(1)}} ${{c1y.toFixed(1)}}, ${{tx.toFixed(1)}} ${{c2y.toFixed(1)}}, ${{tx.toFixed(1)}} ${{ty.toFixed(1)}}`;

    const kind = e.kind || "flow";
    const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
    path.setAttribute("d", d);
    path.setAttribute("class", `edge-path kind-${{kind}}`);
    path.dataset.from = e.from;
    path.dataset.to = e.to;
    const marker = kind === "error" ? "url(#arr-err)" : kind === "http" ? "url(#arr-http)" : "url(#arr)";
    path.setAttribute("marker-end", marker);
    svgEdges.appendChild(path);

    if (e.label) {{
      const lbl = document.createElement("div");
      lbl.className = `edge-label kind-${{kind}}`;
      lbl.style.left = ((sx + tx) / 2) + "px";
      lbl.style.top = ((sy + ty) / 2) + "px";
      lbl.textContent = e.label;
      elLabels.appendChild(lbl);
    }}
  }}

  for (const el of elNodes.children) {{
    const id = el.dataset.id;
    el.onmouseenter = () => {{
      const downs = outMap.get(id) || new Set();
      const ups = inMap.get(id) || new Set();
      for (const nodeEl of elNodes.children) {{
        const nid = nodeEl.dataset.id;
        const rel = nid === id || downs.has(nid) || ups.has(nid);
        nodeEl.classList.toggle("dim", !rel);
        nodeEl.classList.toggle("hi-up", ups.has(nid));
        nodeEl.classList.toggle("hi-down", downs.has(nid));
      }}
      for (const path of svgEdges.querySelectorAll("path.edge-path")) {{
        const isOut = path.dataset.from === id;
        const isIn = path.dataset.to === id;
        path.classList.toggle("hi-down", isOut);
        path.classList.toggle("hi-up", isIn);
        path.classList.toggle("dim", !isOut && !isIn);
        if (isOut) path.setAttribute("marker-end", "url(#arr-down)");
        else if (isIn) path.setAttribute("marker-end", "url(#arr-hi)");
      }}
    }};
    el.onmouseleave = () => clearHighlight();
  }}

  state.bounds = {{ x: 0, y: 0, w: maxBandW, h: curY - BAND_GAP }};
  if (shouldFit) fitView();
}}

function buildFlowGraph(rootFlowId) {{
  const rootFlow = MODEL.flows[rootFlowId];
  if (!rootFlow) return {{ children: [], edges: [], meta: {{}} }};

  const meta = {{}};

  function instantiate(flowId, prefix, ancestors) {{
    const flow = MODEL.flows[flowId];
    const children = [];
    const edges = [];
    const idMap = {{}};

    for (const n of flow.nodes) {{
      const uid = `${{prefix}}${{n.id}}`;
      idMap[n.id] = uid;
      const canExpand = Boolean(n.expandable && n.target && !ancestors.has(n.target) && MODEL.flows[n.target]);
      const isExpanded = canExpand && state.expandedCalls.has(uid);

      if (isExpanded) {{
        const callee = MODEL.flows[n.target];
        const nextAnc = new Set(ancestors);
        nextAnc.add(n.target);
        const sub = instantiate(n.target, `${{uid}}/`, nextAnc);
        const isHttp = Boolean(n.io === "NET" || callee.http);
        const lbl = isHttp && callee.http ? `${{callee.http}} · ${{callee.name}}` : n.label;
        meta[uid] = {{
          id: uid,
          kind: "cluster",
          expandedCall: true,
          isHttp,
          label: lbl,
          target: n.target,
          snippet: n.snippet,
        }};
        children.push({{
          id: uid,
          layoutOptions: {{
            "elk.algorithm": "layered",
            "elk.direction": "DOWN",
            "elk.padding": "[top=36,left=18,bottom=18,right=18]",
            "elk.nodeSize.constraints": "MINIMUM_SIZE",
            "elk.nodeSize.minimum": `(${{Math.max(170, lbl.length * 7.6 + 44)}}, 64)`,
            "elk.spacing.nodeNode": "22",
            "elk.layered.spacing.nodeNodeBetweenLayers": "32",
            "elk.edgeRouting": "ORTHOGONAL",
          }},
          children: sub.children,
          edges: sub.edges,
        }});
      }} else {{
        const subLbl = n.target && MODEL.flows[n.target]?.http ? MODEL.flows[n.target].http : "";
        const box = measureBox({{ ...n, id: uid, expandable: canExpand, sub: subLbl }});
        meta[uid] = {{ ...n, id: uid, expandable: canExpand, sub: subLbl }};
        children.push({{ id: uid, width: box.width, height: box.height }});
      }}
    }}

    flow.edges.forEach((e, idx) => {{
      const fr = idMap[e.from];
      const to = idMap[e.to];
      if (!fr || !to) return;
      edges.push({{
        id: `${{prefix}}e${{idx}}`,
        sources: [fr],
        targets: [to],
        _kind: e.kind || "flow",
        _label: e.label || "",
      }});
    }});

    return {{ children, edges }};
  }}

  const built = instantiate(rootFlowId, "", new Set([rootFlowId]));
  return {{ children: built.children, edges: built.edges, meta }};
}}

function buildModuleGraph(modName) {{
  // Keep only real multi-step flows (or HTTP routes), hiding 1-line logistic helpers!
  const allModFlows = Object.values(MODEL.flows).filter((f) => f.module === modName);
  let modFlows = allModFlows.filter((f) => f.nodes.length >= 2 || f.http);
  if (!modFlows.length) modFlows = allModFlows;
  modFlows.sort((a, b) => b.nodes.length - a.nodes.length);
  if (modFlows.length > 36) modFlows = modFlows.slice(0, 36);

  const byId = new Set(modFlows.map((f) => f.id));
  const meta = {{}};
  const children = [];
  const edges = [];
  const seenEdges = new Set();

  const byOwner = new Map();
  for (const f of modFlows) {{
    if (!byOwner.has(f.owner)) byOwner.set(f.owner, []);
    byOwner.get(f.owner).push(f);
  }}

  for (const [owner, fns] of byOwner.entries()) {{
    const cid = `own:${{owner}}`;
    meta[cid] = {{ id: cid, kind: "cluster", label: owner }};
    const kids = [];
    for (const f of fns) {{
      const uid = `fn:${{f.id}}`;
      const node = {{
        id: uid,
        kind: "call",
        label: f.http ? `${{f.http}} · ${{f.name}}` : `${{f.name}}()`,
        target: f.id,
        expandable: f.nodes.length > 0,
        inner_count: f.nodes.length,
        io: f.http ? "NET" : null,
        async: f.async,
        openFlow: f.id,
      }};
      const box = measureBox(node);
      meta[uid] = node;
      kids.push({{ id: uid, width: box.width, height: box.height }});

      for (const inner of f.nodes) {{
        if (inner.target && byId.has(inner.target) && inner.target !== f.id) {{
          const ek = `${{uid}}->fn:${{inner.target}}`;
          if (!seenEdges.has(ek)) {{
            seenEdges.add(ek);
            edges.push({{
              id: ek,
              sources: [uid],
              targets: [`fn:${{inner.target}}`],
              _kind: inner.async ? "async" : "flow",
              _label: "",
            }});
          }}
        }}
      }}
    }}
    const ownIds = new Set(kids.map((k) => k.id));
    const localEdges = [];
    for (let i = edges.length - 1; i >= 0; i--) {{
      if (ownIds.has(edges[i].sources[0]) && ownIds.has(edges[i].targets[0])) {{
        localEdges.push(edges.splice(i, 1)[0]);
      }}
    }}
    children.push({{
      id: cid,
      layoutOptions: {{
        "elk.algorithm": "layered",
        "elk.direction": "DOWN",
        "elk.separateConnectedComponents": "true",
        "elk.aspectRatio": "1.5",
        "elk.spacing.componentComponent": "16",
        "elk.padding": "[top=32,left=16,bottom=16,right=16]",
        "elk.nodeSize.constraints": "MINIMUM_SIZE",
        "elk.nodeSize.minimum": `(${{Math.max(150, owner.length * 8 + 32)}}, 64)`,
        "elk.spacing.nodeNode": "16",
        "elk.layered.spacing.nodeNodeBetweenLayers": "24",
        "elk.edgeRouting": "ORTHOGONAL",
      }},
      children: kids,
      edges: localEdges,
    }});
  }}
  return {{ children, edges, meta }};
}}

async function renderDiagram(shouldFit = false) {{
  document.body.className = `mode-${{state.mode}}`;
  renderCrumbs();

  if (state.mode === "system") {{
    renderSystemView(shouldFit);
    return;
  }}

  const built = state.mode === "module"
    ? buildModuleGraph(state.targetId)
    : buildFlowGraph(state.targetId);

  const elkGraph = {{
    id: "root",
    layoutOptions: {{
      "elk.algorithm": "layered",
      "elk.direction": "DOWN",
      "elk.hierarchyHandling": state.mode === "module" ? "SEPARATE_CHILDREN" : "INCLUDE_CHILDREN",
      "elk.separateConnectedComponents": "true",
      "elk.aspectRatio": "1.6",
      "elk.edgeRouting": "ORTHOGONAL",
      "elk.spacing.nodeNode": "28",
      "elk.layered.spacing.nodeNodeBetweenLayers": "44",
      "elk.spacing.edgeNode": "22",
      "elk.spacing.edgeEdge": "14",
      "elk.layered.cycleBreaking.strategy": "MODEL_ORDER",
      "elk.layered.considerModelOrder.strategy": "NODES_AND_EDGES",
      "elk.layered.nodePlacement.strategy": "NETWORK_SIMPLEX",
      "elk.layered.crossingMinimization.strategy": "LAYER_SWEEP",
    }},
    children: built.children,
    edges: built.edges,
  }};

  try {{
    const laid = await elk.layout(elkGraph);
    paintElk(laid, built.meta);
    if (shouldFit) fitView();
  }} catch (err) {{
    console.error("ELK layout error:", err);
    elNodes.innerHTML = `<div class="node kind-io io-ERR" style="left:40px;top:80px;width:420px;height:60px"><div class="node-title">${{esc(err.message || String(err))}}</div></div>`;
  }}
}}

function collectAbs(node, ox, oy, outBoxes, outEdges) {{
  const x = (node.x || 0) + ox;
  const y = (node.y || 0) + oy;
  if (node.id !== "root") {{
    outBoxes.push({{ id: node.id, x, y, w: node.width || 0, h: node.height || 0, isCluster: Boolean(node.children?.length) }});
  }}
  const childOx = node.id === "root" ? 0 : x;
  const childOy = node.id === "root" ? 0 : y;
  for (const e of node.edges || []) {{
    outEdges.push({{ edge: e, ox: childOx, oy: childOy }});
  }}
  for (const c of node.children || []) {{
    collectAbs(c, childOx, childOy, outBoxes, outEdges);
  }}
}}

function paintElk(laid, meta) {{
  elClusters.innerHTML = "";
  elNodes.innerHTML = "";
  elLabels.innerHTML = "";
  svgEdges.innerHTML = svgDefs();

  const boxes = [];
  const edgeEntries = [];
  collectAbs(laid, 0, 0, boxes, edgeEntries);

  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const b of boxes) {{
    minX = Math.min(minX, b.x);
    minY = Math.min(minY, b.y);
    maxX = Math.max(maxX, b.x + b.w);
    maxY = Math.max(maxY, b.y + b.h);
  }}
  if (isFinite(minX)) {{
    state.bounds = {{ x: minX, y: minY, w: Math.max(120, maxX - minX), h: Math.max(80, maxY - minY) }};
  }}

  const adj = new Map();
  for (const {{ edge }} of edgeEntries) {{
    const s = edge.sources?.[0];
    const t = edge.targets?.[0];
    if (!s || !t) continue;
    if (!adj.has(s)) adj.set(s, new Set());
    if (!adj.has(t)) adj.set(t, new Set());
    adj.get(s).add(t);
    adj.get(t).add(s);
  }}

  for (const b of boxes) {{
    const m = meta[b.id] || {{ id: b.id, label: b.id }};
    if (b.isCluster) {{
      const div = document.createElement("div");
      div.className = "cluster" + (m.expandedCall ? " expanded-call" : "") + (m.isHttp ? " http-call" : "");
      div.dataset.id = b.id;
      div.style.left = b.x + "px";
      div.style.top = b.y + "px";
      div.style.width = b.w + "px";
      div.style.height = b.h + "px";

      const head = document.createElement("div");
      head.className = "cluster-head" + (m.expandedCall ? " clickable" : "");
      head.innerHTML = `<span>${{esc(m.label)}}</span>${{m.expandedCall ? "<span>▾</span>" : ""}}`;
      if (m.expandedCall) {{
        head.onclick = (ev) => {{
          ev.stopPropagation();
          state.expandedCalls.delete(b.id);
          renderDiagram(false);
        }};
      }}
      div.appendChild(head);
      elClusters.appendChild(div);
      continue;
    }}

    const div = document.createElement("div");
    const ioClass = m.io ? ` io-${{m.io}}` : "";
    div.className = `node kind-${{m.kind || "call"}}${{ioClass}}`;
    div.dataset.id = b.id;
    div.style.left = b.x + "px";
    div.style.top = b.y + "px";
    div.style.width = b.w + "px";
    div.style.height = b.h + "px";

    let badges = "";
    if (m.io) badges += `<span class="badge io io-${{m.io}}">${{esc(m.io)}}</span>`;
    if (m.expandable) badges += `<span class="badge exp">▸ ${{m.inner_count || ""}}</span>`;

    const prefix = m.async ? "⟳ " : "";
    let html = `<div class="node-row"><span class="node-title" title="${{esc(m.label)}}">${{prefix}}${{esc(m.label)}}</span>${{badges}}</div>`;
    if (m.sub && !state.openSnippets.has(b.id)) {{
      html += `<div class="node-sub">${{esc(m.sub)}}</div>`;
    }}
    if (state.openSnippets.has(b.id) && m.snippet) {{
      html += `<pre class="snippet">${{esc(m.snippet.split("\\n").slice(0, 14).join("\\n"))}}</pre>`;
    }}
    div.innerHTML = html;

    div.onmouseenter = () => highlightFlow(b.id, adj);
    div.onmouseleave = () => clearHighlight();

    div.onclick = (ev) => {{
      ev.stopPropagation();
      if (m.openFlow) {{
        navigate("flow", m.openFlow);
        return;
      }}
      if (m.expandable) {{
        state.expandedCalls.add(b.id);
        renderDiagram(false);
        return;
      }}
      if (m.snippet) {{
        toggleSnippet(b.id);
      }}
    }};

    div.ondblclick = (ev) => {{
      ev.stopPropagation();
      if (m.target && MODEL.flows[m.target]) {{
        navigate("flow", m.target);
      }} else if (m.snippet) {{
        toggleSnippet(b.id);
      }}
    }};

    elNodes.appendChild(div);
  }}

  for (const {{ edge, ox, oy }} of edgeEntries) {{
    const sec = edge.sections?.[0];
    if (!sec) continue;
    const pts = [sec.startPoint, ...(sec.bendPoints || []), sec.endPoint].map((p) => ({{
      x: p.x + ox,
      y: p.y + oy,
    }}));
    const d = pts.map((p, idx) => `${{idx === 0 ? "M" : "L"}} ${{p.x.toFixed(1)}} ${{p.y.toFixed(1)}}`).join(" ");
    const kind = edge._kind || "flow";
    const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
    path.setAttribute("d", d);
    path.setAttribute("class", `edge-path kind-${{kind}}`);
    path.dataset.from = edge.sources?.[0] || "";
    path.dataset.to = edge.targets?.[0] || "";
    const marker = kind === "error" ? "url(#arr-err)" : kind === "http" ? "url(#arr-http)" : "url(#arr)";
    path.setAttribute("marker-end", marker);
    svgEdges.appendChild(path);

    if (edge._label) {{
      const mid = pts[Math.floor(pts.length / 2)];
      const prev = pts[Math.max(0, Math.floor(pts.length / 2) - 1)];
      const lx = (mid.x + prev.x) / 2;
      const ly = (mid.y + prev.y) / 2;
      const lbl = document.createElement("div");
      lbl.className = `edge-label kind-${{kind}}`;
      lbl.style.left = lx + "px";
      lbl.style.top = ly + "px";
      lbl.textContent = edge._label;
      elLabels.appendChild(lbl);
    }}
  }}
}}

function toggleSnippet(id) {{
  if (state.openSnippets.has(id)) state.openSnippets.delete(id);
  else state.openSnippets.add(id);
  renderDiagram(false);
}}

function highlightFlow(focusId, adj) {{
  const related = new Set([focusId, ...(adj.get(focusId) || [])]);
  for (const el of elNodes.children) {{
    el.classList.toggle("dim", !related.has(el.dataset.id));
  }}
  for (const path of svgEdges.querySelectorAll("path.edge-path")) {{
    const hit = path.dataset.from === focusId || path.dataset.to === focusId;
    path.classList.toggle("dim", !hit);
    path.classList.toggle("hi", hit);
    if (hit) path.setAttribute("marker-end", "url(#arr-hi)");
  }}
}}

function clearHighlight() {{
  for (const el of elNodes.children) {{
    el.classList.remove("dim", "hi-up", "hi-down");
  }}
  for (const path of svgEdges.querySelectorAll("path.edge-path")) {{
    path.classList.remove("dim", "hi", "hi-up", "hi-down");
    const kind = [...path.classList].find((c) => c.startsWith("kind-")) || "";
    const marker = kind === "kind-error" ? "url(#arr-err)" : kind === "kind-http" ? "url(#arr-http)" : "url(#arr)";
    path.setAttribute("marker-end", marker);
  }}
}}

function fitView() {{
  const b = state.bounds;
  const padX = 36;
  const topOffset = 60;
  const padBottom = 28;
  const vw = Math.max(200, window.innerWidth - padX * 2);
  const vh = Math.max(200, window.innerHeight - topOffset - padBottom);
  const k = Math.min(1.05, Math.max(0.08, Math.min(vw / b.w, vh / b.h)));
  state.pan = {{
    x: padX + (vw - b.w * k) / 2 - b.x * k,
    y: topOffset + Math.max(0, (vh - b.h * k) / 2) - b.y * k,
    k,
  }};
  applyTransform();
}}

function navigate(mode, targetId) {{
  state.mode = mode;
  state.targetId = targetId;
  state.expandedCalls.clear();
  state.openSnippets.clear();
  const val = `${{mode}}::${{targetId}}`;
  if ([...picker.options].some((o) => o.value === val)) picker.value = val;
  renderDiagram(true);
}}

function esc(s) {{
  return String(s ?? "").replace(/[&<>"]/g, (c) => ({{ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }}[c]));
}}

let dragging = false, sx = 0, sy = 0;
stage.onmousedown = (e) => {{
  if (e.target.closest(".node") || e.target.closest(".cluster-head.clickable")) return;
  dragging = true;
  sx = e.clientX - state.pan.x;
  sy = e.clientY - state.pan.y;
  stage.classList.add("panning");
}};
window.onmousemove = (e) => {{
  if (!dragging) return;
  state.pan.x = e.clientX - sx;
  state.pan.y = e.clientY - sy;
  applyTransform();
}};
window.onmouseup = () => {{ dragging = false; stage.classList.remove("panning"); }};
stage.addEventListener("wheel", (e) => {{
  e.preventDefault();
  if (e.ctrlKey || e.metaKey) {{
    const factor = Math.exp(-e.deltaY * 0.008);
    const nk = Math.min(2.4, Math.max(0.15, state.pan.k * factor));
    const ratio = nk / state.pan.k;
    state.pan.x = e.clientX - (e.clientX - state.pan.x) * ratio;
    state.pan.y = e.clientY - (e.clientY - state.pan.y) * ratio;
    state.pan.k = nk;
  }} else {{
    state.pan.x -= e.deltaX;
    state.pan.y -= e.deltaY;
  }}
  applyTransform();
}}, {{ passive: false }});

picker.onchange = () => {{
  const [mode, target] = picker.value.split("::");
  navigate(mode, target);
}};
document.getElementById("btnFit").onclick = () => fitView();
document.getElementById("btnCollapse").onclick = () => {{
  state.expandedCalls.clear();
  state.openSnippets.clear();
  renderDiagram(true);
}};
window.addEventListener("resize", () => fitView());

const allFlowIds = Object.keys(MODEL.flows).sort();
searchInput.oninput = () => {{
  const q = searchInput.value.trim().toLowerCase();
  if (!q) {{ resultsBox.classList.remove("open"); return; }}
  const hits = allFlowIds.filter((id) => id.toLowerCase().includes(q)).slice(0, 24);
  resultsBox.innerHTML = "";
  for (const fid of hits) {{
    const f = MODEL.flows[fid];
    const row = document.createElement("div");
    row.className = "res-item";
    row.innerHTML = `<span>${{esc(fid.replace(/^py:/, ""))}}</span><span class="res-mod">${{esc(f.module.replace(/^py:/, ""))}} · ${{f.nodes.length}}</span>`;
    row.onclick = () => {{
      searchInput.value = "";
      resultsBox.classList.remove("open");
      navigate("flow", fid);
    }};
    resultsBox.appendChild(row);
  }}
  resultsBox.classList.toggle("open", hits.length > 0);
}};
document.addEventListener("click", (e) => {{
  if (!e.target.closest("#search") && !e.target.closest("#results")) resultsBox.classList.remove("open");
}});
window.addEventListener("keydown", (e) => {{
  if (e.key === "/" && document.activeElement !== searchInput) {{
    e.preventDefault();
    searchInput.focus();
  }} else if (e.key === "Escape") {{
    resultsBox.classList.remove("open");
    searchInput.blur();
    if (state.mode === "flow") {{
      const f = MODEL.flows[state.targetId];
      if (f) navigate("module", f.module);
    }} else if (state.mode === "module") {{
      navigate("system", "system");
    }}
  }} else if ((e.key === "f" || e.key === "F") && document.activeElement !== searchInput) {{
    fitView();
  }}
}});

populatePicker();
const params = new URLSearchParams(location.search);
const initFlow = params.get("flow");
const initMod = params.get("module");
const initExpand = (params.get("expand") || "").split(",").filter(Boolean);
if (initFlow && MODEL.flows[initFlow]) {{
  state.mode = "flow";
  state.targetId = initFlow;
  initExpand.forEach((id) => state.expandedCalls.add(id));
  const val = `flow::${{initFlow}}`;
  if ([...picker.options].some((o) => o.value === val)) picker.value = val;
  renderDiagram(true);
}} else if (initMod) {{
  navigate("module", initMod);
}} else {{
  navigate("system", "system");
}}
</script>
</body>
</html>
"""
