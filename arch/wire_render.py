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
<title>ImportJobs.send · Sea of Nodes</title>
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
    display: flex; align-items: center; gap: 8px; pointer-events: none; flex-wrap: wrap;
  }}
  .hud > * {{ pointer-events: auto; }}
  .pill {{
    background: rgba(255,255,255,0.96); backdrop-filter: blur(10px);
    border: 1px solid #e2e8f0; border-radius: 99px;
    padding: 5px 11px; font-size: 11px; display: inline-flex; align-items: center; gap: 7px;
  }}
  button.pill {{ cursor: pointer; font-weight: 600; }}
  button.pill:hover {{ border-color: #111827; }}
  .ok {{ font-family: ui-monospace, Menlo, monospace; font-weight: 700; color: #059669; }}
  .bad {{ font-family: ui-monospace, Menlo, monospace; font-weight: 700; color: #dc2626; }}
  .dot {{ width: 8px; height: 8px; border-radius: 99px; display: inline-block; }}
  .spacer {{ flex: 1; }}
  .edge {{ fill: none; stroke-linecap: round; stroke-linejoin: round; transition: opacity 0.14s, stroke-width 0.12s; }}
  .edge-hit {{ fill: none; stroke: transparent; stroke-width: 12px; cursor: pointer; }}
  .edge.kind-flow {{ stroke: #64748b; stroke-width: 1.45; }}
  .edge.kind-yes {{ stroke: #059669; stroke-width: 1.65; }}
  .edge.kind-no {{ stroke: #94a3b8; stroke-width: 1.45; }}
  .edge.kind-loop {{ stroke: #7c3aed; stroke-width: 1.55; }}
  .edge.kind-call {{ stroke: #2563eb; stroke-width: 1.75; opacity: 0.82; }}
  .edge.kind-entry {{ stroke: #4f46e5; stroke-width: 1.7; opacity: 0.88; }}
  .edge.kind-http {{ stroke: #ea580c; stroke-width: 2.0; stroke-dasharray: 6 3; }}
  .edge.kind-err {{ stroke: #dc2626; stroke-width: 1.6; stroke-dasharray: 4 3; }}
  .edge.kind-data {{ stroke-width: 1.9; opacity: 0.88; }}
  .edge.dim {{ opacity: 0.08; }}
  .edge.hi {{ opacity: 1 !important; stroke-width: 3.0px !important; }}
  .edge-lbl {{
    paint-order: stroke; stroke: #fafafa; stroke-width: 4px; stroke-linejoin: round;
    font-size: 9px; font-weight: 700; pointer-events: none;
  }}
  .node {{ cursor: pointer; transition: opacity 0.14s; }}
  .node.dim {{ opacity: 0.16; }}
  .grp-rect {{ pointer-events: none; }}
  #tip {{
    position: fixed; z-index: 30; pointer-events: none; display: none;
    background: #0f172a; color: #f8fafc; padding: 9px 11px; border-radius: 9px;
    font-size: 11px; line-height: 1.42; border: 1px solid #334155;
    box-shadow: 0 10px 26px rgba(15,23,42,0.28); max-width: 560px;
  }}
  #tip .th {{ font-weight: 700; color: #93c5fd; font-family: ui-monospace, Menlo, monospace; margin-bottom: 3px; }}
  #tip .ts {{ color: #cbd5e1; margin-bottom: 5px; font-size: 10.5px; }}
  #tip pre {{
    margin: 0; white-space: pre-wrap; word-break: break-word;
    font-family: ui-monospace, Menlo, monospace; font-size: 10.5px; color: #e2e8f0;
    background: #1e293b; padding: 6px 8px; border-radius: 6px;
    max-height: 60vh; overflow-y: auto;
  }}
</style>
</head>
<body>
<div class="hud">
  <span class="pill"><strong>ImportJobs.send</strong><span class="ok" id="cov"></span><span class="ok" id="verify"></span></span>
  <span class="pill">
    <span style="display:inline-flex;align-items:center;gap:4px"><i class="dot" style="background:#4f46e5"></i>Action</span>
    <span style="display:inline-flex;align-items:center;gap:4px"><i class="dot" style="background:#0d9488"></i>Job(s)</span>
    <span style="display:inline-flex;align-items:center;gap:4px"><i class="dot" style="background:#0284c7"></i>Phase</span>
    <span style="display:inline-flex;align-items:center;gap:4px"><i class="dot" style="background:#0891b2"></i>Step</span>
    <span style="display:inline-flex;align-items:center;gap:4px"><i class="dot" style="background:#7c3aed"></i>ID</span>
    <span style="display:inline-flex;align-items:center;gap:4px"><i class="dot" style="background:#dc2626"></i>Error</span>
    <span style="display:inline-flex;align-items:center;gap:4px"><i class="dot" style="background:#ea580c"></i>URL/HTTP</span>
    <span style="display:inline-flex;align-items:center;gap:4px"><i class="dot" style="background:#111827"></i>Bool</span>
  </span>
  <div class="spacer"></div>
  <button class="pill" id="btnStart">Start</button>
  <button class="pill" id="btnVideo">VideoReaderView</button>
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

const ROLE_STYLE = {{
  View: {{ fill: "rgba(238,242,255,0.72)", stroke: "#6366f1", text: "#312e81", dash: "none", tag: "VIEW" }},
  Orchestrator: {{ fill: "rgba(255,255,255,0.92)", stroke: "#4f46e5", text: "#1e1b4b", dash: "none", tag: "ORCHESTRATOR" }},
  Reducer: {{ fill: "rgba(240,253,250,0.82)", stroke: "#0d9488", text: "#115e59", dash: "6 4", tag: "REDUCER · PURE" }},
  Algorithm: {{ fill: "rgba(245,243,255,0.78)", stroke: "#7c3aed", text: "#4c1d95", dash: "5 3", tag: "ALGORITHM" }},
  Adapter: {{ fill: "rgba(255,247,237,0.82)", stroke: "#ea580c", text: "#9a3412", dash: "none", tag: "ADAPTER · I/O" }},
  Contract: {{ fill: "rgba(248,250,252,0.88)", stroke: "#475569", text: "#0f172a", dash: "3 3", tag: "CONTRACT" }},
  Data: {{ fill: "rgba(240,249,255,0.8)", stroke: "#0284c7", text: "#0c4a6e", dash: "none", tag: "DATA" }},
  Endpoint: {{ fill: "rgba(255,247,237,0.88)", stroke: "#ea580c", text: "#9a3412", dash: "none", tag: "ENDPOINT" }},
  Worker: {{ fill: "rgba(255,247,237,0.80)", stroke: "#fb923c", text: "#9a3412", dash: "none", tag: "WORKER" }},
}};

function varColor(name, type = "") {{
  const t = String(type || "");
  if (MODEL.typeColors?.[t]) return MODEL.typeColors[t];
  const n = String(name || "").toLowerCase();
  if (n.includes("action")) return "#4f46e5";
  if (n.includes("phase")) return "#0284c7";
  if (n.includes("place")) return "#14b8a6";
  if (n.includes("step")) return "#0891b2";
  if (n.includes("input")) return "#6366f1";
  if (n.includes("job") && !n.includes("id")) return "#0d9488";
  if (n.includes("id") || n === "index") return "#7c3aed";
  if (n.includes("url") || n.includes("page") || n.includes("address") || n.includes("folder")) return "#ea580c";
  if (n.includes("issue") || n.includes("error")) return "#dc2626";
  if (n.includes("delay") || n.includes("duration") || n.includes("interval")) return "#d97706";
  if (n.includes("conn")) return "#2563eb";
  if (n.includes("bool") || n.includes("flag") || n.startsWith("is") || n.startsWith("has")) return "#111827";
  return "#0d9488";
}}

function lightenHex(hex) {{
  const map = {{
    "#4f46e5": "#eef2ff", "#0284c7": "#e0f2fe", "#14b8a6": "#ccfbf1",
    "#0891b2": "#cffafe", "#6366f1": "#eef2ff", "#0d9488": "#f0fdfa",
    "#7c3aed": "#f5f3ff", "#ea580c": "#fff7ed", "#dc2626": "#fef2f2",
    "#d97706": "#fffbeb", "#2563eb": "#eff6ff", "#111827": "#f1f5f9",
    "#64748b": "#f8fafc",
  }};
  return map[hex] || "#f0fdfa";
}}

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

function fnDisplayName(fn, fid) {{
  if (!fn) return fid;
  const owner = fn.owner && fn.owner !== "global" ? `${{fn.owner}}.` : "";
  return `${{owner}}${{fn.name}}`;
}}

function fmtExpr(e) {{
  if (!e) return "";
  if (["try", "await", "opt_try", "force_try", "opt_eval"].includes(e.kind)) return fmtExpr(e.arg);
  if (e.kind === "closure") return e.body ? fmtExpr(e.body) : "fn";
  if (e.kind === "ref") return splitWords(e.name);
  if (e.kind === "literal") return e.litKind === "string" ? `"${{e.value}}"` : String(e.value);
  if (e.kind === "member") return `.${{e.name}}`;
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
    const bList = e.bindings?.length ? e.bindings.join(", ") : e.binding;
    const v = fmtExpr(e.value);
    if (e.pattern && e.pattern !== "some" && e.pattern !== "type") {{
      return bList ? `.${{e.pattern}}(${{bList}}) = ${{v}}` : `.${{e.pattern}} = ${{v}}`;
    }}
    if (e.pattern === "some") {{
      const normB = String(bList || "").replace(/[\\s_,]+/g, "").toLowerCase();
      const normV = String(v || "").replace(/[\\s_]+/g, "").toLowerCase();
      if (!bList) return `has ${{v}}`;
      if (normB === normV) return `${{bList}} exists`;
      return `${{bList}} from ${{v}}`;
    }}
    if (e.pattern === "type") return `${{v}} is type`;
    return `${{v}} matches ${{e.pattern}}`;
  }}
  if (e.kind === "ternary") return `${{fmtExpr(e.cond)}} ? ${{fmtExpr(e.then)}} : ${{fmtExpr(e.else)}}`;
  if (e.kind === "call") {{
    const cname = e.callee?.name || e.callee?.field || "call";
    const args = (e.args || []).map((a) => fmtExpr(a.value)).filter(Boolean).join(", ");
    return args ? `${{cname}}(${{args}})` : `${{cname}}()`;
  }}
  if (e.kind === "raw") return "";
  return e.name || "";
}}

function collectRefs(e, out = new Set()) {{
  if (!e || typeof e !== "object") return out;
  if (e.kind === "ref" && e.name && !["self", "nil", "true", "false", "Void", "Unknown"].includes(e.name)) {{
    out.add(e.name);
  }}
  if (e.arg) collectRefs(e.arg, out);
  if (e.base) collectRefs(e.base, out);
  if (e.left) collectRefs(e.left, out);
  if (e.right) collectRefs(e.right, out);
  if (e.cond) collectRefs(e.cond, out);
  if (e.then) collectRefs(e.then, out);
  if (e.else) collectRefs(e.else, out);
  if (e.value) collectRefs(e.value, out);
  if (e.callee) collectRefs(e.callee, out);
  if (e.body) collectRefs(e.body, out);
  for (const a of e.args || []) collectRefs(a.value, out);
  for (const it of e.items || []) collectRefs(it, out);
  return out;
}}

function wrapLines(text, maxChars = 44) {{
  const s = String(text || "").trim();
  if (!s) return [""];
  if (s.length <= maxChars) return [s];
  const words = s.split(/\\s+/);
  const lines = [];
  let cur = "";
  for (const w of words) {{
    if (!cur) cur = w;
    else if (cur.length + 1 + w.length <= maxChars) cur += " " + w;
    else {{
      lines.push(cur);
      cur = w;
    }}
  }}
  if (cur) lines.push(cur);
  return lines;
}}

function snippet(fn, line, pad = 2) {{
  if (!fn?.src || !line) return "";
  const out = [];
  for (let ln = line - pad; ln <= line + pad; ln += 1) {{
    const txt = fn.src[String(ln)];
    if (txt !== undefined) out.push(`${{ln === line ? "▸" : " "}} ${{ln}}: ${{txt}}`);
  }}
  return out.join("\\n");
}}

function fullSnippet(fn) {{
  if (!fn?.src) return "";
  const keys = Object.keys(fn.src).map(Number).sort((a, b) => a - b);
  return keys.map((k) => `${{k}}: ${{fn.src[String(k)]}}`).join("\\n");
}}

function el(tag, attrs = {{}}, parent = world) {{
  const n = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v !== undefined && v !== null) n.setAttribute(k, String(v));
  parent.appendChild(n);
  return n;
}}

function showTip(ev, title, sub, code) {{
  tip.innerHTML = "";
  const h = document.createElement("div"); h.className = "th"; h.textContent = title; tip.appendChild(h);
  if (sub) {{ const s = document.createElement("div"); s.className = "ts"; s.textContent = sub; tip.appendChild(s); }}
  if (code) {{ const p = document.createElement("pre"); p.textContent = code; tip.appendChild(p); }}
  tip.style.display = "block";
  const tx = Math.min(window.innerWidth - 580, ev.clientX + 14);
  const ty = Math.min(window.innerHeight - 300, ev.clientY + 14);
  tip.style.left = Math.max(12, tx) + "px";
  tip.style.top = Math.max(52, ty) + "px";
}}
function hideTip() {{ tip.style.display = "none"; }}

const markerCache = new Set();
function ensureMarker(key, color) {{
  const id = `arr_${{key.replace(/[^a-zA-Z0-9_]/g, "_")}}`;
  if (markerCache.has(id)) return id;
  markerCache.add(id);
  const m = el("marker", {{ id, viewBox: "0 0 10 10", refX: 8.5, refY: 5, markerWidth: 5.5, markerHeight: 5.5, orient: "auto" }}, defs);
  el("path", {{ d: "M 0 1.4 L 9 5 L 0 8.6 z", fill: color }}, m);
  return id;
}}

function mkMarkers() {{
  defs.innerHTML = "";
  markerCache.clear();
  const base = {{
    flow: "#64748b", yes: "#059669", no: "#94a3b8", loop: "#7c3aed",
    call: "#2563eb", entry: "#4f46e5", http: "#ea580c", err: "#dc2626",
  }};
  for (const [k, c] of Object.entries(base)) ensureMarker(k, c);
}}

function collectCalls(fn) {{
  const calls = [];
  const paramNames = new Set((fn.params || []).map((p) => p.name));
  const resolveArg = (ac) => {{
    const c = ac?.callee;
    if (!c || c.kind === "member") return null;
    const name = c.name || c.field || "";
    if (!name) return null;
    const base = c.base?.name || c.base?.field || "";
    if (base === "self") {{
      const c1 = `${{fn.owner}}.${{name}}`;
      if (MODEL.functions[c1]) return c1;
      if (fn.owner === "ServerPort" && MODEL.functions[`ServerClient.${{name}}`]) return `ServerClient.${{name}}`;
      return null;
    }}
    if (base) {{
      if (base === "port") return MODEL.functions[`ServerClient.${{name}}`] ? `ServerClient.${{name}}` : (MODEL.functions[`ServerPort.${{name}}`] ? `ServerPort.${{name}}` : null);
      if (base === "schedule") return MODEL.functions[`PollSchedule.${{name}}`] ? `PollSchedule.${{name}}` : null;
      return MODEL.functions[`${{base}}.${{name}}`] ? `${{base}}.${{name}}` : null;
    }}
    if (paramNames.has(name)) return null;
    const own = `${{fn.owner}}.${{name}}`;
    if (MODEL.functions[own]) return own;
    if (fn.owner === "ServerClient" && MODEL.functions[`ServerPort.${{name}}`]) return `ServerPort.${{name}}`;
    if (MODEL.functions[`global.${{name}}`]) return `global.${{name}}`;
    return null;
  }};
  const walk = (stmts) => {{
    for (const s of stmts || []) {{
      if (s.calleeId && MODEL.functions[s.calleeId]) calls.push(s.calleeId);
      if (s.kind === "call") {{
        let cur = s.value;
        while (cur && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(cur.kind)) cur = cur.arg;
        if (cur?.kind === "call") {{
          for (const a of cur.args || []) {{
            let ac = a.value;
            while (ac && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(ac.kind)) ac = ac.arg;
            const hit = resolveArg(ac);
            if (hit) calls.push(hit);
          }}
        }}
      }}
      if (s.closureBody) walk(s.closureBody);
      if (s.body) walk(s.body);
      if (s.then) walk(s.then);
      if (s.else) walk(s.else);
      if (s.try) walk(s.try);
      for (const ct of s.catches || []) {{
        if (ct.calleeId && MODEL.functions[ct.calleeId]) calls.push(ct.calleeId);
        walk(ct.body);
      }}
      for (const cs of s.cases || []) walk(cs.body);
    }}
  }};
  walk(fn.body);
  return calls;
}}

function analyzeReachable(entryId) {{
  const visited = new Set();
  const inDegree = {{}};
  const queue = [entryId];
  if (MODEL.functions["VideoReaderView.refreshSubtitles"]) queue.push("VideoReaderView.refreshSubtitles");
  while (queue.length) {{
    const fid = queue.shift();
    if (visited.has(fid)) continue;
    const fn = MODEL.functions[fid];
    if (!fn) continue;
    visited.add(fid);
    const targets = new Set(collectCalls(fn));
    if (fn.httpTarget && MODEL.functions[fn.httpTarget]) targets.add(fn.httpTarget);
    for (const t of targets) {{
      if (t !== fid) inDegree[t] = (inDegree[t] || 0) + 1;
      if (!visited.has(t)) queue.push(t);
    }}
  }}
  return {{ reachable: [...visited], inDegree }};
}}

function mkPort(id, side, color, label = "", idx = 0) {{
  return {{
    id, width: 9, height: 9,
    layoutOptions: {{ "elk.port.side": side, "elk.port.index": String(idx) }},
    _color: color, _label: label,
  }};
}}

function buildGraph() {{
  const {{ reachable, inDegree }} = analyzeReachable(MODEL.entry);
  const reachableSet = new Set(reachable);

  const shouldInline = (fid, onStack) => {{
    if (fid === MODEL.entry || fid === "VideoReaderView.refreshSubtitles") return false;
    if (onStack.has(fid)) return false;
    const fn = MODEL.functions[fid];
    if (!fn || fn.http || !reachableSet.has(fid)) return false;
    return (inDegree[fid] || 0) <= 1;
  }};

  const inlinedSet = new Set();
  const topLevelFns = [];
  const markCheck = (fid, onStack) => {{
    if (!shouldInline(fid, onStack)) return;
    inlinedSet.add(fid);
    const nextStack = new Set(onStack);
    nextStack.add(fid);
    const fn = MODEL.functions[fid];
    for (const t of new Set(collectCalls(fn))) markCheck(t, nextStack);
  }};
  for (const fid of reachable) {{
    if (fid === MODEL.entry || fid === "VideoReaderView.refreshSubtitles" || (inDegree[fid] || 0) > 1 || MODEL.functions[fid].http) {{
      topLevelFns.push(fid);
    }}
  }}
  for (const fid of topLevelFns) {{
    const fn = MODEL.functions[fid];
    const st = new Set([fid]);
    for (const t of new Set(collectCalls(fn))) markCheck(t, st);
  }}
  for (const fid of reachable) {{
    if (!inlinedSet.has(fid) && !topLevelFns.includes(fid)) topLevelFns.push(fid);
  }}

  const fnMeta = {{}};
  const nodeMeta = {{}};
  const portMeta = {{}};
  const rootEdges = [];
  const topInPort = {{}};
  const sendEntryPorts = [];
  let eid = 0;

  for (const fid of topLevelFns) {{
    topInPort[fid] = `in::${{fid}}`;
  }}

  function findArgCallee(expr, fn) {{
    let cur = expr;
    while (cur && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(cur.kind)) cur = cur.arg;
    if (cur?.kind !== "call") return null;
    const paramNames = new Set((fn?.params || []).map((p) => p.name));
    for (const a of cur.args || []) {{
      let ac = a.value;
      while (ac && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(ac.kind)) ac = ac.arg;
      const c = ac?.callee;
      if (!c || c.kind === "member") continue;
      const name = c.name || c.field || "";
      const base = c.base?.name || c.base?.field || "";
      if (!name) continue;
      if (base === "self") {{
        const c1 = `${{fn.owner}}.${{name}}`;
        if (MODEL.functions[c1] && reachableSet.has(c1)) return c1;
        if (fn.owner === "ServerPort" && MODEL.functions[`ServerClient.${{name}}`] && reachableSet.has(`ServerClient.${{name}}`)) return `ServerClient.${{name}}`;
        continue;
      }}
      if (base) {{
        if (base === "schedule" && MODEL.functions[`PollSchedule.${{name}}`] && reachableSet.has(`PollSchedule.${{name}}`)) return `PollSchedule.${{name}}`;
        if (base === "port") {{
          if (MODEL.functions[`ServerClient.${{name}}`] && reachableSet.has(`ServerClient.${{name}}`)) return `ServerClient.${{name}}`;
          if (MODEL.functions[`ServerPort.${{name}}`] && reachableSet.has(`ServerPort.${{name}}`)) return `ServerPort.${{name}}`;
        }}
        if (MODEL.functions[`${{base}}.${{name}}`] && reachableSet.has(`${{base}}.${{name}}`)) return `${{base}}.${{name}}`;
        continue;
      }}
      if (paramNames.has(name)) continue;
      const own = `${{fn.owner}}.${{name}}`;
      if (MODEL.functions[own] && reachableSet.has(own)) return own;
      if (fn.owner === "ServerClient" && MODEL.functions[`ServerPort.${{name}}`] && reachableSet.has(`ServerPort.${{name}}`)) return `ServerPort.${{name}}`;
      if (MODEL.functions[`global.${{name}}`] && reachableSet.has(`global.${{name}}`)) return `global.${{name}}`;
    }}
    return null;
  }}

  function buildFnBox(fid, onStack, isInlined, boxKey, parentBoxKey = null) {{
    const fn = MODEL.functions[fid];
    const role = fn.role || (fn.lang === "python" ? "Worker" : "Algorithm");
    const lNodes = [];
    const lEdges = [];
    const lPorts = [];
    let seq = 0;
    const nid = (p) => `${{boxKey}}::${{p}}_${{++seq}}`;
    const isPy = fn.lang === "python";
    const isHttp = Boolean(fn.http);
    const fnSig = fn.params?.length ? `${{fn.name}}(${{fn.params.map((p) => p.name).join(", ")}})` : `${{fn.name}}()`;
    const title = isHttp ? `${{fn.name}} · ${{fn.http}}` : `${{fn.owner && fn.owner !== "global" ? fn.owner + "." : ""}}${{fnSig}}`;
    const isEntry = fid === MODEL.entry;

    const inPortId = isInlined ? `${{boxKey}}::in` : topInPort[fid];
    const inColor = isEntry ? "#4f46e5" : (isHttp ? "#ea580c" : (role === "Reducer" ? "#0d9488" : "#2563eb"));
    const inVarText = fn.params?.length ? fn.params.map((p) => `${{p.name}}${{p.type && p.type !== "Unknown" ? ": " + p.type : ""}}`).join(", ") : "trigger";
    const entryPorts = [];

    if (isEntry) {{
      (MODEL.entryCallers || []).forEach((ec, idx) => {{
        const pid = `ent_p_${{idx}}`;
        const col = ec.caseName === "submit" ? "#4f46e5" : ec.caseName === "deleted" || ec.caseName === "cancelOnServer" ? "#dc2626" : ec.caseName === "retry" ? "#059669" : "#64748b";
        lPorts.push(mkPort(pid, "NORTH", col, "", idx));
        portMeta[pid] = {{ color: col, portal: true, title: `action: ImportAction = ${{ec.callArg}}`, sub: `${{ec.name}}:${{ec.line}} → send` }};
        entryPorts.push(pid);
        sendEntryPorts.push({{ pid, ec, col }});
      }});
      lPorts.push(mkPort(inPortId, "NORTH", "#2563eb", "", entryPorts.length));
      portMeta[inPortId] = {{ color: "#2563eb", portal: true, title: inVarText, sub: "event portal → ImportJobs.send" }};
    }} else {{
      lPorts.push(mkPort(inPortId, "NORTH", inColor, "", 0));
      portMeta[inPortId] = {{ color: inColor, portal: isHttp || fid === "ImportJobs.send", title: inVarText, sub: `in → ${{title}}` }};
    }}

    const paramPortIds = {{}};
    if (!isEntry) {{
      (fn.params || []).forEach((p, idx) => {{
        const pid = `${{boxKey}}::param_${{p.name}}`;
        const pCol = varColor(p.name, p.type);
        lPorts.push(mkPort(pid, "NORTH", pCol, "", idx + 1));
        portMeta[pid] = {{ color: pCol, portal: false, title: `${{p.name}}${{p.type && p.type !== "Unknown" ? ": " + p.type : ""}}`, sub: `parameter → ${{title}}` }};
        paramPortIds[p.name] = pid;
      }});
    }}

    const outPortId = isInlined ? `${{boxKey}}::out` : null;
    if (isInlined) {{
      const retText = fn.returnType && fn.returnType !== "Void" ? fn.returnType : "void";
      lPorts.push(mkPort(outPortId, "SOUTH", "#0d9488", "", 0));
      portMeta[outPortId] = {{ color: "#0d9488", title: retText, sub: `out ← ${{title}}` }};
    }}

    const registerOutCall = (srcNodeId, targetFid, kind, callLabel, line, varHint = "") => {{
      if (!targetFid || !reachableSet.has(targetFid) || targetFid === fid) return;
      if (!topLevelFns.includes(targetFid)) return;
      const tfn = MODEL.functions[targetFid];
      const passedVars = varHint || (tfn?.params?.length ? tfn.params.map((p) => `${{p.name}}${{p.type && p.type !== "Unknown" ? ": " + p.type : ""}}`).join(", ") : "call");
      const pid = `${{boxKey}}::out_${{++seq}}`;
      const pColor = kind === "http" ? "#ea580c" : "#2563eb";
      if (!isInlined) {{
        lPorts.push(mkPort(pid, "SOUTH", pColor, "", seq));
        portMeta[pid] = {{ color: pColor, title: passedVars, sub: `${{title}} → ${{fnDisplayName(tfn, targetFid)}}` }};
        link(lEdges, srcNodeId, pid, kind, "", passedVars, `${{title}} → ${{fnDisplayName(tfn, targetFid)}}`);
        rootEdges.push({{
          id: `r_${{++eid}}`, sources: [pid], targets: [topInPort[targetFid]],
          _kind: kind, _label: callLabel, _color: pColor,
          _tipTitle: kind === "http" ? (callLabel || passedVars) : passedVars,
          _tipSub: `${{title}} → ${{fnDisplayName(tfn, targetFid)}}`,
        }});
      }}
    }};

    const nodeObjs = {{}};
    const nodeInPorts = {{}};
    const nodeOutPorts = {{}};
    function makeNode(id, kind, text, tipTitle, tipSub, code, extra = {{}}) {{
      const lines = wrapLines(text, kind === "cond" ? 40 : 46);
      const maxLen = Math.max(...lines.map((l) => l.length), 8);
      const w = Math.min(460, Math.max(kind === "end" ? 68 : 132, maxLen * 6.9 + 38));
      const h = Math.max(32, lines.length * 14 + 16) + (kind === "cond" ? 6 : 0);
      nodeMeta[id] = {{ id, kind, lines, tipTitle, tipSub, code, fnId: fid, ...extra }};
      const obj = {{
        id, width: w, height: h,
        ports: [],
        layoutOptions: {{ "elk.portConstraints": "FIXED_ORDER" }},
      }};
      nodeObjs[id] = obj;
      nodeInPorts[id] = {{}};
      nodeOutPorts[id] = {{}};
      lNodes.push(obj);
      return id;
    }}

    function ensureNodePort(nodeId, side, key, color, tipTitle, tipSub) {{
      const store = side === "NORTH" ? nodeInPorts[nodeId] : nodeOutPorts[nodeId];
      if (!store) return nodeId;
      if (store[key]) return store[key];
      const obj = nodeObjs[nodeId];
      const pid = `${{nodeId}}::${{side === "NORTH" ? "in" : "out"}}_${{key}}_${{obj.ports.length}}`;
      obj.ports.push(mkPort(pid, side, color, "", obj.ports.length));
      portMeta[pid] = {{ color, title: tipTitle, sub: tipSub }};
      store[key] = pid;
      return pid;
    }}

    function link(arr, fr, to, kind = "flow", label = "", tipTitle = "", tipSub = "", color = null) {{
      if (!fr || !to || fr === to) return;
      eid += 1;
      const edge = {{
        id: `e_${{eid}}`, sources: [fr], targets: [to],
        _kind: kind, _label: label, _color: color,
        _tipTitle: tipTitle || label || (kind === "yes" ? "Bool: true" : kind === "no" ? "Bool: false" : kind === "err" ? "Error" : kind === "loop" ? "next item" : inVarText),
        _tipSub: tipSub || (kind === "data" ? "variable wire" : `${{kind}} wire`),
      }};
      if (label) {{
        edge.labels = [{{ text: label, width: Math.max(18, label.length * 5.8 + 8), height: 12 }}];
      }}
      arr.push(edge);
    }}

    const varDef = {{}};
    const varType = {{}};
    const paramSourcePort = isEntry ? entryPorts[0] || inPortId : inPortId;
    for (const p of fn.params || []) {{
      varDef[p.name] = paramPortIds[p.name] || paramSourcePort;
      varType[p.name] = p.type || "";
    }}
    const paramPortSet = new Set(Object.values(paramPortIds));

    function wireDataInputs(toId, refs) {{
      const wiredFrom = new Set();
      let hasParam = false;
      for (const r of refs) {{
        const defId = varDef[r];
        if (!defId || defId === toId || defId.startsWith(`${{toId}}::`)) continue;
        const col = varColor(r, varType[r]);
        const vLabel = `${{r}}${{varType[r] && varType[r] !== "Unknown" ? ": " + varType[r] : ""}}`;
        const srcP = nodeObjs[defId] ? ensureNodePort(defId, "SOUTH", `${{r}}__to_${{toId}}`, col, vLabel, "variable defined") : defId;
        const dstP = nodeObjs[toId] ? ensureNodePort(toId, "NORTH", r, col, vLabel, "variable read") : toId;
        link(lEdges, srcP, dstP, "data", splitWords(r), vLabel, `data wire: ${{r}}`, col);
        wiredFrom.add(defId);
        if (paramPortSet.has(defId)) hasParam = true;
      }}
      wiredFrom._hasParam = hasParam;
      return wiredFrom;
    }}

    const entryTail = isEntry
      ? [...entryPorts.map((pid) => ({{ id: pid, kind: "entry", varTip: portMeta[pid].title }})), {{ id: inPortId, kind: "flow", varTip: inVarText }}]
      : [{{ id: inPortId, kind: "flow", varTip: inVarText }}];

    if (isHttp && fn.httpTarget && topLevelFns.includes(fn.httpTarget)) {{
      const reqId = makeNode(nid("http"), "http", fn.http, `${{title}} → ${{fn.httpTarget}}`, `${{fn.file}}:${{fn.line}}`, fullSnippet(fn));
      link(lEdges, inPortId, reqId, "flow", "", inVarText, `HTTP request → ${{fn.http}}`);
      registerOutCall(reqId, fn.httpTarget, "http", fn.http, fn.line, fn.http);
      fnMeta[boxKey] = {{ id: boxKey, parentKey: parentBoxKey, fid, title, role, isPy, isHttp, isEntry, isInlined, depth: onStack.size, code: fullSnippet(fn), file: fn.file }};
      return {{
        id: boxKey,
        layoutOptions: {{
          "elk.algorithm": "layered", "elk.direction": "DOWN",
          "elk.padding": "[top=40,left=18,bottom=18,right=18]",
          "elk.portConstraints": "FIXED_ORDER",
        }},
        ports: lPorts, children: lNodes, edges: lEdges,
      }};
    }}

    const localFns = {{}};
    for (const st of fn.body || []) {{
      if (st.kind === "local_fn" && st.name) localFns[st.name] = st;
    }}

    function walkStmts(stmts, incoming, localStack = new Set()) {{
      let tails = incoming;
      for (const s of stmts || []) {{
        if (s.kind === "local_fn") {{
          if (s.name) localFns[s.name] = s;
          continue;
        }}
        const src = snippet(fn, s.line, 2);

        const joinUnified = (toId, dataWiredFrom, k = "flow", lbl = "") => {{
          for (const t of tails) {{
            if (dataWiredFrom && dataWiredFrom.has(t.id) && (k === "flow" || t.kind === "yes")) continue;
            if (dataWiredFrom && dataWiredFrom._hasParam && t.id === inPortId && t.kind === "flow") continue;
            const vTip = t.varTip || lbl || inVarText;
            const dst = nodeObjs[toId] ? ensureNodePort(toId, "NORTH", `__ord_${{t.kind || k}}`, t.kind === "yes" ? "#059669" : t.kind === "no" ? "#94a3b8" : "#64748b", vTip, "order") : toId;
            link(lEdges, t.id, dst, t.kind || k, t.label || lbl, vTip, t.kind === "yes" ? "branch: true" : t.kind === "no" ? "branch: false" : t.kind === "err" ? "thrown error" : "order");
          }}
        }};

        const isPureAlias = (s.kind === "bind" || s.kind === "assign") && s.value && s.value.kind === "ref" && !s.calleeId && !s.closureBody?.length;
        if (isPureAlias) {{
          const srcName = s.value.name;
          if (varDef[srcName]) varDef[s.name] = varDef[srcName];
          else if (tails[0]?.id) varDef[s.name] = tails[0].id;
          varType[s.name] = s.type && s.type !== "Unknown" ? s.type : (varType[srcName] || "");
          tails = tails.map((t) => ({{ ...t, varTip: `${{s.name}}${{varType[s.name] ? ": " + varType[s.name] : ""}}` }}));
          continue;
        }}

        if (s.kind === "call") {{
          let curCall = s.value;
          while (curCall && ["try", "await", "opt_try", "force_try", "opt_eval"].includes(curCall.kind)) curCall = curCall.arg;
          const callShort = curCall?.kind === "call" ? (curCall.callee?.name || curCall.callee?.field || "") : "";
          if (callShort && localFns[callShort] && !localStack.has(callShort) && !s.closureBody?.length) {{
            const lf = localFns[callShort];
            const nextLocal = new Set(localStack);
            nextLocal.add(callShort);
            const argHint = (curCall.args || []).map((a) => fmtExpr(a.value)).filter(Boolean).join(", ");
            tails = walkStmts(lf.body, tails.map((t) => ({{ ...t, varTip: argHint || inVarText }})), nextLocal);
            continue;
          }}
        }}

        if ((s.kind === "bind" || s.kind === "assign") && s.calleeId && shouldInline(s.calleeId, onStack)) {{
          const subKey = `${{boxKey}}::in_${{++seq}}`;
          const isOpen = openAtParent.get(boxKey) === subKey;
          if (!isOpen) {{
            const subFn = MODEL.functions[s.calleeId];
            const subSig = `${{subFn.owner && subFn.owner !== "global" ? subFn.owner + "." : ""}}${{subFn.name}}(${{(subFn.params || []).map((p) => p.name).join(", ")}})`;
            const cid = makeNode(subKey, "collapsed", subSig, subSig, "click to expand (closes siblings)", fullSnippet(subFn), {{ parentKey: boxKey, targetKey: subKey, accentColor: ROLE_STYLE[subFn.role]?.stroke || "#0d9488" }});
            const dw = wireDataInputs(cid, [...collectRefs(s.value)]);
            joinUnified(cid, dw, "flow");
            varDef[s.name] = cid;
            varType[s.name] = s.type && s.type !== "Unknown" ? s.type : (subFn.returnType || "");
            tails = [{{ id: cid, kind: "flow", label: splitWords(s.name), varTip: `${{s.name}}${{varType[s.name] ? ": " + varType[s.name] : ""}}` }}];
            continue;
          }}
          const subStack = new Set(onStack);
          subStack.add(s.calleeId);
          const subBox = buildFnBox(s.calleeId, subStack, true, subKey, boxKey);
          lNodes.push(subBox);
          const dw = wireDataInputs(`${{subKey}}::in`, [...collectRefs(s.value)]);
          joinUnified(`${{subKey}}::in`, dw, "flow");
          varDef[s.name] = `${{subKey}}::out`;
          varType[s.name] = s.type && s.type !== "Unknown" ? s.type : (MODEL.functions[s.calleeId]?.returnType || "");
          tails = [{{ id: `${{subKey}}::out`, kind: "flow", label: splitWords(s.name), varTip: `${{s.name}}${{varType[s.name] ? ": " + varType[s.name] : ""}}` }}];
          continue;
        }}

        if (s.kind === "call" && s.calleeId && shouldInline(s.calleeId, onStack) && !s.closureBody?.length) {{
          const subKey = `${{boxKey}}::in_${{++seq}}`;
          const isOpen = openAtParent.get(boxKey) === subKey;
          if (!isOpen) {{
            const subFn = MODEL.functions[s.calleeId];
            const subSig = `${{subFn.owner && subFn.owner !== "global" ? subFn.owner + "." : ""}}${{subFn.name}}(${{(subFn.params || []).map((p) => p.name).join(", ")}})`;
            const cid = makeNode(subKey, "collapsed", subSig, subSig, "click to expand (closes siblings)", fullSnippet(subFn), {{ parentKey: boxKey, targetKey: subKey, accentColor: ROLE_STYLE[subFn.role]?.stroke || "#0d9488" }});
            const dw = wireDataInputs(cid, [...collectRefs(s.value)]);
            joinUnified(cid, dw, "flow");
            tails = [{{ id: cid, kind: "flow", varTip: subFn.returnType || "void" }}];
            continue;
          }}
          const subStack = new Set(onStack);
          subStack.add(s.calleeId);
          const subBox = buildFnBox(s.calleeId, subStack, true, subKey, boxKey);
          lNodes.push(subBox);
          const dw = wireDataInputs(`${{subKey}}::in`, [...collectRefs(s.value)]);
          joinUnified(`${{subKey}}::in`, dw, "flow");
          tails = [{{ id: `${{subKey}}::out`, kind: "flow", varTip: MODEL.functions[s.calleeId]?.returnType || "void" }}];
          continue;
        }}

        if (s.kind === "bind" || s.kind === "assign") {{
          const isMut = s.kind === "assign";
          const rhs = fmtExpr(s.value);
          const vCol = varColor(s.name, s.type);
          const txt = isMut ? (rhs ? `↻ ${{splitWords(s.name)}} → ${{rhs}}` : `↻ ${{splitWords(s.name)}}`) : (rhs ? `${{splitWords(s.name)}} ← ${{rhs}}` : splitWords(s.name));
          const refs = [...collectRefs(s.value)];
          if (isMut && varDef[s.name] && !refs.includes(s.name)) refs.unshift(s.name);
          const id = makeNode(nid(isMut ? "mut" : "st"), isMut ? "mutate" : "step", txt, `${{title}} · L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src, {{ accentColor: vCol }});
          const dw = wireDataInputs(id, refs);
          joinUnified(id, dw, "flow");
          varDef[s.name] = id;
          varType[s.name] = s.type && s.type !== "Unknown" ? s.type : (varType[s.name] || "");
          const outVar = `${{s.name}}${{varType[s.name] ? ": " + varType[s.name] : ""}}`;
          if (s.calleeId && reachableSet.has(s.calleeId) && s.calleeId !== fid) {{
            registerOutCall(id, s.calleeId, MODEL.functions[s.calleeId].http ? "http" : "call", "", s.line, refs.join(", "));
          }}
          tails = s.closureBody?.length ? walkStmts(s.closureBody, [{{ id, kind: "flow", varTip: outVar }}], localStack) : [{{ id, kind: "flow", varTip: outVar }}];
          continue;
        }}

        if (s.kind === "call") {{
          const argFn = findArgCallee(s.value, fn);
          const txt = fmtExpr(s.value) || (s.calleeId ? fnDisplayName(MODEL.functions[s.calleeId], s.calleeId) : "call");
          const refs = [...collectRefs(s.value)];
          const id = makeNode(nid("cl"), s.calleeId ? "call" : "step", txt, `${{title}} · L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          const dw = wireDataInputs(id, refs);
          joinUnified(id, dw, "flow");
          if (argFn && argFn !== fid && argFn !== s.calleeId) {{
            registerOutCall(id, argFn, "call", "", s.line, refs.join(", "));
          }}
          if (s.calleeId && reachableSet.has(s.calleeId) && s.calleeId !== fid) {{
            registerOutCall(id, s.calleeId, MODEL.functions[s.calleeId].http ? "http" : "call", "", s.line, refs.join(", "));
          }}
          tails = s.closureBody?.length ? walkStmts(s.closureBody, [{{ id, kind: "flow", varTip: refs.join(", ") || "void" }}], localStack) : [{{ id, kind: "flow", varTip: refs.join(", ") || "void" }}];
          continue;
        }}

        if (s.kind === "return") {{
          const rhs = s.value ? fmtExpr(s.value) : "";
          const txt = rhs ? `return ${{rhs}}` : "return";
          const refs = [...collectRefs(s.value)];
          const id = makeNode(nid("ret"), "end", txt, `${{title}} · L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          const dw = wireDataInputs(id, refs);
          joinUnified(id, dw, "flow");
          if (s.calleeId && reachableSet.has(s.calleeId) && s.calleeId !== fid) {{
            registerOutCall(id, s.calleeId, MODEL.functions[s.calleeId].http ? "http" : "call", "", s.line, refs.join(", "));
          }}
          if (isInlined && outPortId) link(lEdges, id, outPortId, "flow", "", rhs || fn.returnType || "return", `return from ${{title}}`);
          tails = [];
          continue;
        }}

        if (s.kind === "throw") {{
          const txt = `throw ${{fmtExpr(s.value)}}`;
          const refs = [...collectRefs(s.value)];
          const id = makeNode(nid("err"), "err", txt, `${{title}} · L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          const dw = wireDataInputs(id, refs);
          joinUnified(id, dw, "err");
          tails = [];
          continue;
        }}

        if (s.kind === "flow_end") {{
          const id = makeNode(nid("br"), "end", s.name, `${{title}} · L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          joinUnified(id, null, "flow");
          tails = [];
          continue;
        }}

        if (s.kind === "if") {{
          const refs = [...collectRefs(s.cond)];
          const cid = makeNode(nid("if"), "cond", fmtExpr(s.cond), `${{title}} · if L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          const dw = wireDataInputs(cid, refs);
          joinUnified(cid, dw, "flow");
          const savedDef = {{ ...varDef }};
          for (const b of s.cond?.bindings || []) {{
            varDef[b] = cid;
            varType[b] = varType[b] || "";
          }}
          const tTails = walkStmts(s.then, [{{ id: cid, kind: "yes", label: "yes", varTip: `Bool: true (${{fmtExpr(s.cond)}})` }}], localStack);
          Object.keys(varDef).forEach((k) => {{ if (!(k in savedDef)) delete varDef[k]; else varDef[k] = savedDef[k]; }});
          const eTails = s.else?.length ? walkStmts(s.else, [{{ id: cid, kind: "no", label: "no", varTip: `Bool: false (${{fmtExpr(s.cond)}})` }}], localStack) : [{{ id: cid, kind: "no", label: "no", varTip: `Bool: false (${{fmtExpr(s.cond)}})` }}];
          tails = [...tTails, ...eTails];
          continue;
        }}

        if (s.kind === "guard") {{
          const refs = [...collectRefs(s.cond)];
          const cid = makeNode(nid("gd"), "cond", fmtExpr(s.cond), `${{title}} · guard L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          const dw = wireDataInputs(cid, refs);
          joinUnified(cid, dw, "flow");
          walkStmts(s.else, [{{ id: cid, kind: "no", label: "else", varTip: `Bool: false (${{fmtExpr(s.cond)}})` }}], localStack);
          for (const b of s.cond?.bindings || []) {{
            varDef[b] = cid;
            varType[b] = varType[b] || "";
          }}
          tails = [{{ id: cid, kind: "yes", label: "ok", varTip: `Bool: true (${{fmtExpr(s.cond)}})` }}];
          continue;
        }}

        if (s.kind === "switch") {{
          const refs = [...collectRefs(s.subject)];
          const subjTxt = fmtExpr(s.subject);
          const cid = makeNode(nid("sw"), "cond", `switch ${{subjTxt}}`, `${{title}} · switch L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          const dw = wireDataInputs(cid, refs);
          joinUnified(cid, dw, "flow");
          const next = [];
          const baseDef = {{ ...varDef }};
          for (const cs of s.cases || []) {{
            const caseDef = {{ ...baseDef }};
            for (const b of cs.bindings || []) {{
              caseDef[b] = cid;
              varType[b] = varType[b] || "";
            }}
            Object.assign(varDef, caseDef);
            const caseLbl = cs.bindings?.length ? `${{splitWords(cs.label)}}(${{cs.bindings.join(", ")}})` : splitWords(cs.label);
            next.push(...walkStmts(cs.body, [{{ id: cid, kind: "flow", label: caseLbl, varTip: `${{subjTxt}}: .${{cs.label}}` }}], localStack));
            Object.keys(varDef).forEach((k) => {{ if (!(k in baseDef)) delete varDef[k]; else varDef[k] = baseDef[k]; }});
          }}
          tails = next.length ? next : [{{ id: cid, kind: "flow", varTip: subjTxt }}];
          continue;
        }}

        if (s.kind === "for") {{
          const refs = [...collectRefs(s.iter)];
          const lid = makeNode(nid("for"), "cond", `for ${{splitWords(s.var)}} in ${{fmtExpr(s.iter)}}`, `${{title}} · for L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          const dw = wireDataInputs(lid, refs);
          joinUnified(lid, dw, "flow");
          varDef[s.var] = lid;
          const bt = walkStmts(s.body, [{{ id: lid, kind: "yes", label: "item", varTip: `${{s.var}} (element of ${{fmtExpr(s.iter)}})` }}], localStack);
          for (const t of bt) link(lEdges, t.id, lid, "loop", "", `next ${{s.var}}`, "loop back");
          tails = [{{ id: lid, kind: "no", label: "done", varTip: `after ${{fmtExpr(s.iter)}}` }}];
          continue;
        }}

        if (s.kind === "while") {{
          const refs = [...collectRefs(s.cond)];
          const lid = makeNode(nid("wh"), "cond", fmtExpr(s.cond), `${{title}} · while L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          const dw = wireDataInputs(lid, refs);
          joinUnified(lid, dw, "flow");
          const bt = walkStmts(s.body, [{{ id: lid, kind: "yes", label: "loop", varTip: `Bool: true (${{fmtExpr(s.cond)}})` }}], localStack);
          for (const t of bt) link(lEdges, t.id, lid, "loop", "", `re-check ${{fmtExpr(s.cond)}}`, "loop back");
          tails = [{{ id: lid, kind: "no", label: "done", varTip: `Bool: false (${{fmtExpr(s.cond)}})` }}];
          continue;
        }}

        if (s.kind === "try") {{
          const tryTails = walkStmts(s.try, tails, localStack);
          const out = [...tryTails];
          const errSrc = tails[0]?.id || inPortId;
          for (const ct of s.catches || []) {{
            const rawWhere = ct.where ? fmtExpr(ct.where) : "";
            const cid = makeNode(nid("cat"), "err", rawWhere || "catch error", `${{title}} · catch L${{ct.line}}`, `${{fn.file}}:${{ct.line}}`, snippet(fn, ct.line, 2));
            link(lEdges, errSrc, cid, "err", "err", rawWhere || "Error", "thrown exception");
            varDef["error"] = cid;
            varType["error"] = "Error";
            if (ct.calleeId && reachableSet.has(ct.calleeId) && ct.calleeId !== fid) {{
              registerOutCall(cid, ct.calleeId, "call", "", ct.line, "error: Error");
            }}
            out.push(...walkStmts(ct.body, [{{ id: cid, kind: "err", varTip: rawWhere || "error: Error" }}], localStack));
          }}
          tails = out;
          continue;
        }}

        if (s.kind === "defer") {{
          const did = makeNode(nid("def"), "step", "defer / finally", `${{title}} · L${{s.line}}`, `${{fn.file}}:${{s.line}}`, src);
          joinUnified(did, null, "flow");
          walkStmts(s.body, [{{ id: did, kind: "flow", varTip: inVarText }}], localStack);
          tails = [{{ id: did, kind: "flow", varTip: inVarText }}];
        }}
      }}
      return tails;
    }}

    const endTails = walkStmts(fn.body, entryTail);
    if (endTails.length) {{
      if (isInlined && outPortId) {{
        for (const t of endTails) link(lEdges, t.id, outPortId, t.kind || "flow", t.label || "", t.varTip || fn.returnType || "void", `return from ${{title}}`);
      }} else {{
        const exitId = makeNode(nid("end"), "end", "done", `${{title}} exit`, `${{fn.file}}:${{fn.endLine || fn.line}}`, "");
        for (const t of endTails) link(lEdges, t.id, exitId, t.kind || "flow", t.label || "", t.varTip || "done", `exit ${{title}}`);
      }}
    }}

    fnMeta[boxKey] = {{ id: boxKey, parentKey: parentBoxKey, fid, title, role, isPy, isHttp, isEntry, isInlined, depth: onStack.size, code: fullSnippet(fn), file: fn.file }};
    return {{
      id: boxKey,
      layoutOptions: {{
        "elk.algorithm": "layered",
        "elk.direction": "DOWN",
        "elk.padding": "[top=40,left=20,bottom=20,right=20]",
        "elk.spacing.nodeNode": "22",
        "elk.layered.spacing.nodeNodeBetweenLayers": "34",
        "elk.spacing.edgeEdge": "12",
        "elk.spacing.edgeNode": "16",
        "elk.spacing.portPort": "10",
        "elk.layered.mergeEdges": "false",
        "elk.edgeRouting": "ORTHOGONAL",
        "elk.portConstraints": "FIXED_ORDER",
        "elk.separateConnectedComponents": "false",
      }},
      ports: lPorts,
      children: lNodes,
      edges: lEdges,
    }};
  }}

  const rootChildren = [];
  for (const fid of topLevelFns) {{
    rootChildren.push(buildFnBox(fid, new Set([fid]), false, fid));
  }}

  for (const item of sendEntryPorts) {{
    const ec = item.ec;
    const lbl = `${{ec.name}}:${{ec.line}}`;
    nodeMeta[ec.id] = {{
      id: ec.id, kind: "entry",
      lines: [lbl, ec.callArg],
      tipTitle: `${{ec.file}}:${{ec.line}}`,
      tipSub: `View trigger → ImportJobs.send(action)`,
      code: ec.code.join("\\n"),
      fnId: null, accentColor: item.col,
    }};
    rootChildren.push({{
      id: ec.id,
      width: Math.max(150, Math.max(lbl.length, ec.callArg.length) * 6.3 + 28),
      height: 44,
      layoutOptions: {{ "elk.layered.layering.layerConstraint": "FIRST" }},
    }});
    rootEdges.push({{
      id: `ent_${{++eid}}`, sources: [ec.id], targets: [item.pid],
      _kind: "entry", _label: ec.caseName, _color: item.col,
      _tipTitle: `action: ImportAction = ${{ec.callArg}}`,
      _tipSub: `${{ec.name}}:${{ec.line}} → ImportJobs.send`,
    }});
  }}

  const dedup = new Set();
  const cleanRootEdges = [];
  for (const e of rootEdges) {{
    const k = `${{e.sources[0]}}->${{e.targets[0]}}`;
    if (dedup.has(k)) continue;
    dedup.add(k);
    cleanRootEdges.push(e);
  }}

  return {{
    graph: {{
      id: "root",
      layoutOptions: {{
        "elk.algorithm": "layered",
        "elk.direction": "DOWN",
        "elk.hierarchyHandling": "SEPARATE_CHILDREN",
        "elk.aspectRatio": "1.55",
        "elk.spacing.nodeNode": "34",
        "elk.layered.spacing.nodeNodeBetweenLayers": "54",
        "elk.spacing.edgeNode": "18",
        "elk.spacing.edgeEdge": "12",
        "elk.layered.mergeEdges": "false",
        "elk.edgeRouting": "ORTHOGONAL",
      }},
      children: rootChildren,
      edges: cleanRootEdges,
    }},
    fnMeta,
    nodeMeta,
    portMeta,
    inlinedCount: inlinedSet.size,
  }};
}}

let bounds = {{ minX: 0, minY: 0, maxX: 1200, maxY: 800 }};
let startBox = null;
let videoBox = null;
let pan = {{ x: 40, y: 60, k: 0.5 }};

function collect(node, ox, oy, boxes, ports, edges) {{
  const x = (node.x || 0) + ox;
  const y = (node.y || 0) + oy;
  if (node.id !== "root") {{
    boxes.push({{ id: node.id, x, y, w: node.width || 0, h: node.height || 0, isGroup: Boolean(node.children?.length) }});
    for (const p of node.ports || []) {{
      ports.push({{ id: p.id, x: x + (p.x || 0), y: y + (p.y || 0), w: p.width || 9, h: p.height || 9, side: p.layoutOptions?.["elk.port.side"] }});
    }}
  }}
  const cx = node.id === "root" ? 0 : x;
  const cy = node.id === "root" ? 0 : y;
  for (const e of node.edges || []) edges.push({{ e, ox: cx, oy: cy }});
  for (const c of node.children || []) collect(c, cx, cy, boxes, ports, edges);
}}

function verifyAndPaint(laid, built) {{
  const {{ fnMeta, nodeMeta, portMeta, inlinedCount }} = built;
  world.innerHTML = "";
  mkMarkers();
  const boxes = [];
  const ports = [];
  const edges = [];
  collect(laid, 0, 0, boxes, ports, edges);

  const valid = new Set([...boxes.map((b) => b.id), ...ports.map((p) => p.id)]);
  let dangling = 0;
  for (const {{ e }} of edges) {{
    if (!valid.has(e.sources[0]) || !valid.has(e.targets[0])) dangling += 1;
  }}

  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const b of boxes) {{
    if (b.id === MODEL.entry) startBox = b;
    if (b.id === "VideoReaderView.refreshSubtitles") videoBox = b;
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
  const gPorts = el("g", {{}});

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
    const m = fnMeta[b.id] || {{ title: b.id, role: "Algorithm", depth: 1 }};
    const rs = ROLE_STYLE[m.role] || ROLE_STYLE.Algorithm;
    el("rect", {{
      x: b.x, y: b.y, width: b.w, height: b.h, rx: 10,
      fill: rs.fill, stroke: m.isEntry ? "#4f46e5" : rs.stroke,
      "stroke-width": m.isEntry ? 2.6 : 1.5,
      "stroke-dasharray": rs.dash,
      class: "grp-rect",
    }}, gGroup);
    const labelTxt = `${{m.isEntry ? "START · " : ""}}${{m.title}}`;
    const titleEl = el("text", {{
      x: b.x + 12, y: b.y + 20, "font-size": 11, "font-weight": 700,
      "font-family": "ui-monospace, Menlo, monospace",
      style: "cursor:pointer",
      fill: rs.text,
    }}, gGroup);
    titleEl.textContent = labelTxt;
    titleEl.onmouseenter = (ev) => showTip(ev, m.title, `${{m.role}} · ${{m.file || ""}}${{m.isInlined ? " · click title to collapse" : ""}}`, m.code);
    titleEl.onmouseleave = hideTip;
    if (m.isInlined && m.parentKey) {{
      titleEl.onclick = (ev) => {{
        ev.stopPropagation();
        if (openAtParent.get(m.parentKey) === m.id) openAtParent.delete(m.parentKey);
        else openAtParent.set(m.parentKey, m.id);
        rebuildLayout();
      }};
    }}
  }}

  const clearHi = () => {{
    world.querySelectorAll(".node").forEach((n) => n.classList.remove("dim"));
    world.querySelectorAll(".edge").forEach((p) => p.classList.remove("dim", "hi"));
    hideTip();
  }};

  for (const {{ e, ox, oy }} of edges) {{
    const sec = e.sections?.[0];
    if (!sec) continue;
    const pts = [sec.startPoint, ...(sec.bendPoints || []), sec.endPoint].map((p) => [p.x + ox, p.y + oy]);
    const d = pts.map((p, i) => `${{i === 0 ? "M" : "L"}} ${{p[0].toFixed(1)}} ${{p[1].toFixed(1)}}`).join(" ");
    const kind = e._kind || "flow";
    const layer = (kind === "call" || kind === "http" || kind === "entry") ? gCross : gEdges;
    const markerId = e._color ? ensureMarker(`c_${{e._color}}`, e._color) : ensureMarker(kind, "#64748b");
    el("path", {{
      d, stroke: e._color || undefined,
      class: `edge kind-${{kind}}`, "marker-end": `url(#${{markerId}})`,
      "data-from": e.sources[0], "data-to": e.targets[0],
    }}, layer);
    const hit = el("path", {{ d, class: "edge-hit" }}, layer);
    hit.onmouseenter = (ev) => {{
      world.querySelectorAll(".edge").forEach((p) => {{
        const same = p.dataset.from === e.sources[0] && p.dataset.to === e.targets[0];
        p.classList.toggle("hi", same);
        p.classList.toggle("dim", !same);
      }});
      showTip(ev, e._tipTitle, e._tipSub, "");
    }};
    hit.onmouseleave = clearHi;
    if (e._label) {{
      const lbl = e.labels?.[0];
      const lx = lbl?.x !== undefined ? lbl.x + ox + (lbl.width || 0) / 2 : pts[Math.floor(pts.length / 2)][0];
      const ly = lbl?.y !== undefined ? lbl.y + oy + (lbl.height || 10) * 0.78 : pts[Math.floor(pts.length / 2)][1] - 4;
      el("text", {{
        x: lx, y: ly, "text-anchor": "middle", class: "edge-lbl",
        fill: e._color || (kind === "yes" ? "#059669" : kind === "err" ? "#dc2626" : kind === "http" ? "#ea580c" : "#475569"),
      }}, layer).textContent = e._label;
    }}
  }}

  for (const b of boxes) {{
    if (b.isGroup) continue;
    const m = nodeMeta[b.id];
    if (!m) continue;
    const g = el("g", {{ class: "node", "data-id": b.id }}, gNodes);
    let fill = "#ffffff";
    let stroke = "#94a3b8";
    let textCol = "#0f172a";
    let rx = 8;
    if (m.kind === "collapsed") {{
      const ac = m.accentColor || "#0d9488";
      fill = lightenHex(ac);
      stroke = ac;
      textCol = "#0f172a";
      rx = 9;
    }} else if (m.kind === "mutate") {{
      const ac = m.accentColor || "#0d9488";
      fill = lightenHex(ac);
      stroke = ac;
      textCol = "#0f172a";
      rx = b.h / 2;
    }} else if (m.kind === "entry") {{
      const ac = m.accentColor || "#4f46e5";
      fill = lightenHex(ac);
      stroke = ac;
      textCol = "#0f172a";
      rx = 8;
    }} else if (m.kind === "cond") {{
      fill = "#111827"; stroke = "#111827"; textCol = "#ffffff"; rx = 7;
    }} else if (m.kind === "err") {{
      fill = "#fef2f2"; stroke = "#dc2626"; textCol = "#dc2626";
    }} else if (m.kind === "http") {{
      fill = "#fff7ed"; stroke = "#ea580c"; textCol = "#9a3412";
    }} else if (m.kind === "end") {{
      fill = "#ecfdf5"; stroke = "#059669"; textCol = "#065f46"; rx = b.h / 2;
    }} else if (m.kind === "call") {{
      fill = "#eff6ff"; stroke = "#2563eb"; textCol = "#0f172a";
    }}
    el("rect", {{ x: b.x, y: b.y, width: b.w, height: b.h, rx, fill, stroke, "stroke-width": m.kind === "mutate" ? 2.0 : 1.5 }}, g);
    m.lines.forEach((ln, idx) => {{
      const startY = b.y + b.h / 2 - ((m.lines.length - 1) * 14) / 2 + 4;
      const ty = startY + idx * 14;
      el("text", {{
        x: b.x + b.w / 2, y: ty, "text-anchor": "middle",
        "font-size": idx === 1 && m.kind === "entry" ? 9.5 : 10.6,
        "font-weight": m.kind === "call" || m.kind === "cond" || m.kind === "mutate" || idx === 0 ? 700 : 600,
        fill: idx === 1 && m.kind === "entry" ? (m.accentColor || "#4338ca") : textCol,
      }}, g).textContent = ln;
    }});

    g.onmouseenter = (ev) => {{
      const rel = new Set([b.id, ...(adj.get(b.id) || [])]);
      gNodes.querySelectorAll(".node").forEach((n) => n.classList.toggle("dim", !rel.has(n.dataset.id)));
      showTip(ev, m.tipTitle, m.tipSub, m.code);
    }};
    g.onmouseleave = clearHi;
    if (m.kind === "collapsed" && m.parentKey) {{
      g.onclick = (ev) => {{
        ev.stopPropagation();
        openAtParent.set(m.parentKey, m.targetKey);
        rebuildLayout();
      }};
    }}
  }}

  for (const p of ports) {{
    const pm = portMeta[p.id] || {{ color: "#475569", title: p.id, sub: "", portal: false }};
    const cx = p.x + p.w / 2;
    const cy = p.y + p.h / 2;
    let target;
    if (pm.portal) {{
      target = el("g", {{ style: "cursor:pointer" }}, gPorts);
      el("circle", {{ cx, cy, r: 7.2, fill: "#ffffff", stroke: pm.color, "stroke-width": 2.0 }}, target);
      el("circle", {{ cx, cy, r: 3.6, fill: pm.color }}, target);
    }} else {{
      target = el("circle", {{
        cx, cy, r: 3.8,
        fill: pm.color, stroke: "#ffffff", "stroke-width": 1.4,
        style: "cursor:pointer",
      }}, gPorts);
    }}
    target.onmouseenter = (ev) => showTip(ev, pm.title, pm.sub, "");
    target.onmouseleave = hideTip;
  }}

  const stats = {{ functions: Object.keys(fnMeta).length, inlined: inlinedCount, nodes: boxes.filter((b) => !b.isGroup).length, ports: ports.length, edges: edges.length, dataEdges: edges.filter((x) => x.e._kind === "data").length, dangling, bounds }};
  window.__ELK_STATS__ = stats;
  const v = document.getElementById("verify");
  v.textContent = `${{stats.functions}} fn (${{stats.inlined}} inlined) · ${{stats.dataEdges}} data / ${{stats.edges}} wires · ${{dangling}} dangling`;
  v.className = dangling === 0 ? "ok" : "bad";
}}

function applyPan() {{
  world.setAttribute("transform", `translate(${{pan.x}}, ${{pan.y}}) scale(${{pan.k}})`);
}}
function fit() {{
  const bw = Math.max(200, bounds.maxX - bounds.minX);
  const bh = Math.max(200, bounds.maxY - bounds.minY);
  const pad = 54;
  const k = Math.min(1.0, Math.max(0.03, Math.min((window.innerWidth - pad * 2) / bw, (window.innerHeight - pad * 2) / bh)));
  pan = {{ x: pad + (window.innerWidth - pad * 2 - bw * k) / 2 - bounds.minX * k, y: pad + (window.innerHeight - pad * 2 - bh * k) / 2 - bounds.minY * k, k }};
  applyPan();
}}
function focusBox(box, maxK = 0.95) {{
  if (!box) return fit();
  const k = Math.min(maxK, (window.innerWidth - 120) / Math.max(box.w, 400), (window.innerHeight - 120) / Math.max(box.h, 400));
  pan = {{ x: (window.innerWidth - box.w * k) / 2 - box.x * k, y: (window.innerHeight - box.h * k) / 2 - box.y * k + 22, k }};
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
    const nk = Math.min(3.0, Math.max(0.03, pan.k * f));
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
document.getElementById("btnStart").onclick = () => focusBox(startBox, 0.9);
document.getElementById("btnVideo").onclick = () => focusBox(videoBox, 0.95);

const openAtParent = new Map();
let hasInitialFit = false;
async function rebuildLayout() {{
  const built = buildGraph();
  const laid = await elk.layout(built.graph);
  verifyAndPaint(laid, built);
  if (!hasInitialFit) {{
    hasInitialFit = true;
    fit();
  }}
}}
rebuildLayout();
</script>
</body>
</html>
"""
