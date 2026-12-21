"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Panel = void 0;
// The pairup side panel: status, tour notes + diagram, plan, activity and chat.
const vscode = require("vscode");
const core_1 = require("./core");
const state_1 = require("./state");
const diagramIds = new WeakMap();
let nextDiagramId = 1;
class Panel {
    p;
    view;
    pending = false;
    focusChatNext = false;
    constructor(p) {
        this.p = p;
    }
    resolveWebviewView(view) {
        this.view = view;
        view.webview.options = { enableScripts: true };
        view.webview.html = HTML;
        view.webview.onDidReceiveMessage((m) => this.onMessage(m));
        view.onDidChangeVisibility(() => this.update());
        this.update();
    }
    reveal(focusChat = false) {
        if (focusChat)
            this.focusChatNext = true;
        if (this.view) {
            this.view.show(true);
            if (focusChat)
                this.view.webview.postMessage({ type: 'focusChat' });
        }
        else {
            vscode.commands.executeCommand('pairup.panel.focus');
        }
    }
    /** Re-render soon (coalesces bursts of events). */
    update() {
        if (this.pending)
            return;
        this.pending = true;
        setTimeout(() => { this.pending = false; this.post().catch(() => { }); }, 30);
    }
    async post() {
        if (!this.view)
            return;
        const i = state_1.S.stopView ?? state_1.S.stops.length - 1;
        const st = state_1.S.stops[i];
        let notes = null;
        if (st) {
            const live = i === state_1.S.stops.length - 1;
            notes = {
                n: i + 1, of: Math.max(state_1.S.plan.length, state_1.S.stops.length),
                title: st.title || this.p.relpath(st.path),
                loc: `${this.p.relpath(st.path)}:${st.s}${st.e !== st.s ? '-' + st.e : ''}` + (st.review ? (0, core_1.reviewTag)(st.review) : ''),
                html: await (0, core_1.markdown)(st.text),
                hint: !live ? 'an earlier stop: next goes forward again' : state_1.S.showWaiter ? 'next when you are done · back · ask' : '',
            };
        }
        const seen = [...new Set(state_1.S.stops.map((x) => x.node).filter(Boolean))];
        const state = {
            session: state_1.S.session || null, title: state_1.S.title, mode: state_1.S.mode, status: this.p.statusLine(),
            playing: state_1.S.playing, waiting: !!state_1.S.showWaiter, finished: state_1.S.finished, ended: state_1.S.ended,
            plan: state_1.S.plan.map((it) => ({ ...it, files: state_1.S.mode === 'tour' ? [] : it.files })),
            touched: [...state_1.S.touched.keys()].sort().map((p) => ({ rel: this.p.relpath(p), off: !this.p.inPlan(this.p.relpath(p)) })),
            log: state_1.S.log.slice(-200),
            chat: state_1.S.chat.map((c) => ({ who: c.who, html: c.html, text: c.text })),
            notes,
            attachment: state_1.S.attachment ? { label: `${state_1.S.attachment.rel}:${state_1.S.attachment.s}-${state_1.S.attachment.e}`, lines: state_1.S.attachment.text.split('\n').length,
                preview: state_1.S.attachment.text.split('\n').slice(0, 6).join('\n') } : null,
            diagram: state_1.S.diagram ? {
                id: diagramIds.get(state_1.S.diagram.render) ?? (diagramIds.set(state_1.S.diagram.render, nextDiagramId), nextDiagramId++),
                title: state_1.S.diagram.spec.title || '', width: state_1.S.diagram.render.width, height: state_1.S.diagram.render.height,
                boxes: state_1.S.diagram.render.boxes, edges: state_1.S.diagram.render.edges,
                current: st?.node || null, seen,
            } : null,
        };
        await this.view.webview.postMessage({ type: 'state', state });
        if (this.focusChatNext) {
            this.focusChatNext = false;
            this.view.webview.postMessage({ type: 'focusChat' });
        }
    }
    onMessage(m) {
        const p = this.p;
        if (m.type === 'send')
            return p.userMessage(String(m.text || ''));
        if (m.type === 'node')
            return p.selectNode(String(m.id));
        if (m.type === 'cmd') {
            const cmds = {
                toggle: () => p.toggle(), ask: () => p.ask(false), continue: () => p.continue(), next: () => p.next(),
                prev: () => p.prev(), skip: () => p.skip(), faster: () => p.faster(), normal: () => p.normalSpeed(),
                mode: () => p.switchMode(), brief: () => p.brief(), end: () => p.endSession(), attach: () => p.claim(),
                detach: () => p.detach(),
                decisions: () => p.decisions(),
            };
            cmds[m.cmd]?.();
        }
    }
}
exports.Panel = Panel;
const HTML = /* html */ `<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline';">
<style>
  body { font-family: var(--vscode-font-family); font-size: var(--vscode-font-size); color: var(--vscode-foreground); padding: 0 8px 8px; }
  h3 { font-size: 11px; text-transform: uppercase; letter-spacing: .06em; color: var(--vscode-descriptionForeground); margin: 14px 0 6px; }
  .status { font-weight: 600; margin: 8px 0 6px; }
  .bar { display: flex; flex-wrap: wrap; gap: 4px; }
  button { background: var(--vscode-button-secondaryBackground); color: var(--vscode-button-secondaryForeground); border: none;
    padding: 3px 8px; border-radius: 2px; cursor: pointer; font-size: 12px; }
  button.primary { background: var(--vscode-button-background); color: var(--vscode-button-foreground); }
  button:hover { filter: brightness(1.15); }
  .muted { color: var(--vscode-descriptionForeground); }
  .plan div { padding: 1px 0; }
  .plan .active { color: var(--vscode-textLink-foreground); }
  .plan .done { color: var(--vscode-descriptionForeground); }
  .files { color: var(--vscode-descriptionForeground); font-size: 11px; padding-left: 18px; }
  .warn { color: var(--vscode-editorWarning-foreground); }
  #log { max-height: 34vh; overflow-y: auto; font-size: 12px; border-left: 2px solid var(--vscode-panel-border); padding-left: 6px; }
  #log div { padding: 1px 0; white-space: pre-wrap; }
  #log .narration { color: var(--vscode-foreground); padding: 4px 0; }
  #log .tool { color: var(--vscode-descriptionForeground); }
  #log .user { color: var(--vscode-terminal-ansiGreen); }
  #log .decision { color: var(--vscode-terminal-ansiMagenta); }
  #log .active { color: var(--vscode-textLink-foreground); }
  #log .edit { color: var(--vscode-gitDecoration-addedResourceForeground); }
  .notes { border: 1px solid var(--vscode-panel-border); border-radius: 3px; padding: 4px 10px; }
  .notes code { font-family: var(--vscode-editor-font-family); }
  .loc { font-family: var(--vscode-editor-font-family); font-size: 11px; color: var(--vscode-descriptionForeground); }
  .dg { overflow-x: auto; }
  .dg svg { display: block; max-width: 100%; height: auto; font-family: var(--vscode-font-family); }
  .dg .node { cursor: pointer; }
  .dg .node rect { fill: var(--vscode-editorWidget-background, var(--vscode-sideBar-background));
    stroke: var(--vscode-widget-border, var(--vscode-contrastBorder, rgba(128,128,128,.45))); stroke-width: 1.2;
    transition: fill .25s, stroke .25s; }
  .dg .node:hover rect { stroke: var(--vscode-focusBorder); }
  .dg .node text { fill: var(--vscode-foreground); font-size: 12px; font-weight: 600; transition: fill .25s; }
  .dg .node text.detail { fill: var(--vscode-descriptionForeground); font-weight: 400; font-size: 10.5px;
    font-family: var(--vscode-editor-font-family); }
  .dg .node.seen rect { stroke: var(--vscode-testing-iconPassed, #3fb950); stroke-width: 1.6; }
  .dg .node .tick { opacity: 0; transition: opacity .25s; }
  .dg .node.seen .tick { opacity: 1; }
  .dg .tick circle { fill: var(--vscode-testing-iconPassed, #3fb950); }
  .dg .tick path { stroke: var(--vscode-sideBar-background, #fff); stroke-width: 1.6; fill: none; }
  .dg .node.cur rect { fill: var(--vscode-button-background); stroke: var(--vscode-focusBorder); stroke-width: 2; }
  .dg .node.cur text { fill: var(--vscode-button-foreground); }
  .dg .node.cur text.detail { fill: var(--vscode-button-foreground); opacity: .8; }
  .dg .edge { fill: none; stroke: var(--vscode-descriptionForeground); stroke-opacity: .55; stroke-width: 1.4;
    transition: stroke .25s, stroke-opacity .25s; }
  .dg .edge.back { stroke-dasharray: 4 3; }
  .dg .edge.hot { stroke: var(--vscode-focusBorder); stroke-opacity: 1; stroke-width: 2; }
  .dg marker path { fill: var(--vscode-descriptionForeground); }
  .dg marker.hot path { fill: var(--vscode-focusBorder); }
  .dg .elabel { fill: var(--vscode-descriptionForeground); font-size: 10.5px; font-style: italic;
    paint-order: stroke; stroke: var(--vscode-sideBar-background, #1e1e1e); stroke-width: 4px; stroke-linejoin: round; }
  #chatlog { max-height: 30vh; overflow-y: auto; }
  .msg { margin: 6px 0; }
  .msg .who { font-size: 11px; font-weight: 600; }
  .msg.you .who { color: var(--vscode-terminal-ansiGreen); }
  .msg.system { color: var(--vscode-descriptionForeground); font-size: 12px; }
  .msg p { margin: 2px 0; }
  .attach { border-left: 2px solid var(--vscode-textLink-foreground); padding: 2px 6px; margin: 6px 0; font-size: 12px; }
  .attach .alabel button { padding: 0 5px; margin-left: 4px; }
  .attach pre { margin: 2px 0 0; max-height: 7em; overflow: auto; font-family: var(--vscode-editor-font-family); }
  textarea { width: 100%; box-sizing: border-box; min-height: 52px; resize: vertical; background: var(--vscode-input-background);
    color: var(--vscode-input-foreground); border: 1px solid var(--vscode-input-border, transparent); font-family: inherit; padding: 4px; }
  .hint { font-size: 11px; color: var(--vscode-descriptionForeground); margin-top: 3px; }
</style></head>
<body>
<div id="top"><p class="muted">No pairup session in this window. Ask your agent to start one, or attach a waiting one.</p>
<div class="bar"><button data-cmd="attach">Attach a session…</button></div></div>
<div id="diagram"></div>
<div id="rest"></div>
<script>
const vscode = acquireVsCodeApi();
let S = null;
const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
document.addEventListener('click', (e) => {
  const b = e.target.closest('[data-cmd]');
  if (b) vscode.postMessage({ type: 'cmd', cmd: b.dataset.cmd });
  const n = e.target.closest('[data-node]');
  if (n) vscode.postMessage({ type: 'node', id: n.dataset.node });
});
document.addEventListener('keydown', (e) => {
  if (e.target.tagName === 'TEXTAREA') {
    if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send(); }
    if (e.key === 'Escape') e.target.blur();
    return;
  }
  const map = { ' ': 'toggle', a: 'ask', n: 'next', N: 'prev', s: 'skip', f: 'faster', F: 'normal', i: 'mode', b: 'brief' };
  if (map[e.key] && !e.ctrlKey && !e.metaKey && !e.altKey) { e.preventDefault(); vscode.postMessage({ type: 'cmd', cmd: map[e.key] }); }
});
function send() {
  const t = document.getElementById('input');
  if (!t || !t.value.trim()) return;
  vscode.postMessage({ type: 'send', text: t.value });
  t.value = '';
}
window.addEventListener('message', (e) => {
  const m = e.data;
  if (m.type === 'state') { S = m.state; render(); }
  if (m.type === 'focusChat') { const t = document.getElementById('input'); if (t) t.focus(); }
});
const CW = 7.4, CH = 17; // pixels per layout cell
const X = (c) => c * CW, Y = (r) => r * CH;
// a polyline with rounded corners
function roundedPath(pts, rad) {
  let d = 'M' + X(pts[0][0]).toFixed(1) + ',' + Y(pts[0][1]).toFixed(1);
  for (let i = 1; i < pts.length; i++) {
    const [x, y] = [X(pts[i][0]), Y(pts[i][1])];
    if (i === pts.length - 1) { d += ' L' + x.toFixed(1) + ',' + y.toFixed(1); break; }
    const [px, py] = [X(pts[i - 1][0]), Y(pts[i - 1][1])], [nx, ny] = [X(pts[i + 1][0]), Y(pts[i + 1][1])];
    const l1 = Math.hypot(x - px, y - py), l2 = Math.hypot(nx - x, ny - y);
    const r = Math.min(rad, l1 / 2, l2 / 2);
    if (!r) { d += ' L' + x.toFixed(1) + ',' + y.toFixed(1); continue; }
    const ax = x - (x - px) / l1 * r, ay = y - (y - py) / l1 * r, bx = x + (nx - x) / l2 * r, by = y + (ny - y) / l2 * r;
    d += ' L' + ax.toFixed(1) + ',' + ay.toFixed(1) + ' Q' + x.toFixed(1) + ',' + y.toFixed(1) + ' ' + bx.toFixed(1) + ',' + by.toFixed(1);
  }
  return d;
}
let dgId = null;
function buildDiagram(d) {
  const W = X(d.width + 1), H = Y(d.height + 0.5);
  let s = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + W.toFixed(0) + ' ' + H.toFixed(0) + '" width="' + W.toFixed(0) + '">'
    + '<defs>'
    + '<marker id="ah" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M0,1 L9,5 L0,9 z"/></marker>'
    + '<marker id="ahh" class="hot" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M0,1 L9,5 L0,9 z"/></marker>'
    + '</defs>';
  d.edges.forEach((e, i) => {
    const pts = e.pts.map((p) => p.slice());
    pts[pts.length - 1][1] -= 0.05; // stop at the box border
    s += '<path class="edge' + (e.back ? ' back' : '') + '" data-from="' + esc(e.from) + '" data-to="' + esc(e.to)
      + '" d="' + roundedPath(pts, 7) + '" marker-end="url(#ah)"/>';
  });
  for (const [id, b] of Object.entries(d.boxes)) {
    const x = X(b.c + 0.5), y = Y(b.r + 0.5), w = X(b.w - 1), h = Y(b.h - 1);
    s += '<g class="node" data-node="' + esc(id) + '"><rect x="' + x.toFixed(1) + '" y="' + y.toFixed(1) + '" width="' + w.toFixed(1)
      + '" height="' + h.toFixed(1) + '" rx="7"/>';
    b.lines.forEach((l, i) => {
      const detail = b.dimFrom && i + 1 >= b.dimFrom;
      s += '<text' + (detail ? ' class="detail"' : '') + ' x="' + (x + w / 2).toFixed(1) + '" y="' + Y(b.r + 1.5 + i).toFixed(1)
        + '" text-anchor="middle" dominant-baseline="central">' + esc(l) + '</text>';
    });
    s += '<g class="tick" transform="translate(' + (x + w - 2).toFixed(1) + ',' + (y + 2).toFixed(1) + ')"><circle r="6"/>'
      + '<path d="M-3,0 L-1,2.2 L3,-2.2"/></g></g>';
  }
  // edge labels beside the arrow into the target; avoid each other and the boxes
  const placed = Object.values(d.boxes).map((b) => [X(b.c), Y(b.r), X(b.c + b.w), Y(b.r + b.h)]);
  const hit = (r) => placed.some((q) => r[0] < q[2] && r[2] > q[0] && r[1] < q[3] && r[3] > q[1]);
  for (const e of d.edges) {
    if (!e.label) continue;
    const [lx, ly] = e.pts[e.pts.length - 1];
    const w = e.label.length * 6.2 + 4, x0 = X(lx), y0 = Y(ly - 1.1);
    let best = null;
    for (const dy of [0, -CH * 0.9, CH * 0.9, -CH * 1.8]) {
      for (const side of [1, -1]) {
        const x = side > 0 ? x0 + 6 : x0 - 6 - w, y = y0 + dy;
        const r = [x, y - 7, x + w, y + 7];
        if (!hit(r)) { best = [x, y, r]; break; }
      }
      if (best) break;
    }
    if (!best) best = [x0 + 6, y0, [x0 + 6, y0 - 7, x0 + 6 + w, y0 + 7]];
    placed.push(best[2]);
    s += '<text class="elabel" x="' + best[0].toFixed(1) + '" y="' + best[1].toFixed(1) + '" dominant-baseline="central">' + esc(e.label) + '</text>';
  }
  return s + '</svg>';
}
// current stop / visited boxes / edges at the current box: classes only, so it animates
function markDiagram(d) {
  const seen = new Set(d.seen);
  document.querySelectorAll('.dg .node').forEach((g) => {
    g.classList.toggle('cur', g.dataset.node === d.current);
    g.classList.toggle('seen', seen.has(g.dataset.node) && g.dataset.node !== d.current);
  });
  document.querySelectorAll('.dg .edge').forEach((p) => {
    const hot = d.current && (p.dataset.from === d.current || p.dataset.to === d.current);
    p.classList.toggle('hot', !!hot);
    p.setAttribute('marker-end', hot ? 'url(#ahh)' : 'url(#ah)');
  });
}
function updateDiagram() {
  const box = document.getElementById('diagram');
  const d = S && S.diagram;
  if (!d) { box.innerHTML = ''; dgId = null; return; }
  if (dgId !== d.id || !box.querySelector('svg')) {
    box.innerHTML = '<h3>' + esc(d.title || 'diagram') + '</h3><div class="dg">' + buildDiagram(d) + '</div>';
    dgId = d.id;
  }
  markDiagram(d);
}
function render() {
  const top = document.getElementById('top'), rest = document.getElementById('rest');
  const draft = document.getElementById('input')?.value || '';
  const hadFocus = document.activeElement && document.activeElement.id === 'input';
  const logEl = document.getElementById('log');
  const atBottom = !logEl || logEl.scrollTop + logEl.clientHeight >= logEl.scrollHeight - 4;
  if (!S || !S.session) {
    top.innerHTML = '<p class="muted">No pairup session in this window. Ask your agent to start one, or attach a waiting one.</p>'
      + '<div class="bar"><button data-cmd="attach">Attach a session…</button></div>';
    rest.innerHTML = '';
    updateDiagram();
    return;
  }
  const tour = S.mode === 'tour';
  let h = '<div class="status">' + esc(S.status) + '</div><div class="bar">';
  if (tour) h += '<button class="primary" data-cmd="next">Next ▸</button><button data-cmd="prev">◂ Back</button>';
  else h += '<button class="primary" data-cmd="toggle">' + (S.playing ? '⏸ Pause' : '▶ Play') + '</button><button data-cmd="skip">Skip</button><button data-cmd="faster">Faster</button>';
  h += '<button data-cmd="ask">Ask</button><button data-cmd="mode">' + (tour ? 'Implement…' : 'Tour…') + '</button>'
    + '<button data-cmd="brief">Brief</button><button data-cmd="end">End</button></div>';
  if (tour && S.notes) {
    const n = S.notes;
    h += '<h3>Stop ' + n.n + '/' + n.of + '</h3><div class="notes"><b>' + esc(n.title) + '</b><div class="loc">' + esc(n.loc) + '</div>'
      + n.html + (n.hint ? '<div class="hint">' + esc(n.hint) + '</div>' : '') + '</div>';
  }
  top.innerHTML = h;
  updateDiagram();
  h = '';
  if (S.plan.length) {
    const done = S.plan.filter((i) => i.status === 'done').length;
    const icon = { pending: '○', active: '▶', done: '✔', dropped: '✗' };
    h += '<h3>' + (tour ? 'Tour' : 'Plan') + ' ' + done + '/' + S.plan.length + '</h3><div class="plan">';
    for (const it of S.plan) {
      h += '<div class="' + it.status + '">' + (icon[it.status] || '○') + ' ' + esc(it.id) + '. ' + esc(it.title) + '</div>';
      if (it.files.length) h += '<div class="files">' + esc(it.files.join(', ')) + '</div>';
    }
    h += '</div>';
  } else h += '<h3>' + (tour ? 'Tour' : 'Plan') + '</h3><div class="muted">' + (tour ? 'no outline yet (the agent is exploring)' : 'no plan yet') + '</div>';
  if (S.touched.length) {
    h += '<h3>Touched</h3>';
    for (const t of S.touched) h += '<div class="' + (t.off ? 'warn' : '') + '">' + (t.off ? '⚠ ' : '') + esc(t.rel) + (t.off ? '  (off-plan)' : '') + '</div>';
  }
  h += '<h3>Activity</h3><div id="log">';
  for (const l of S.log) h += '<div class="' + esc(l.kind) + '">' + (l.icon ? esc(l.icon) + ' ' : '') + esc(l.text) + '</div>';
  h += '</div><h3>Chat</h3><div id="chatlog">';
  for (const c of S.chat) {
    h += '<div class="msg ' + c.who + '">' + (c.who === 'system' ? esc(c.text)
      : '<div class="who">' + c.who + '</div>' + (c.html || '<p>' + esc(c.text) + '</p>')) + '</div>';
  }
  h += '</div>';
  if (S.attachment) {
    h += '<div class="attach"><div class="alabel">📎 ' + esc(S.attachment.label) + ' (' + S.attachment.lines + ' line' + (S.attachment.lines === 1 ? '' : 's')
      + ') <button data-cmd="detach" title="Do not send the code">✕</button></div><pre>' + esc(S.attachment.preview) + '</pre></div>';
  }
  h += '<textarea id="input" placeholder="Message the agent (Enter to send, Shift+Enter for a new line)"></textarea>'
    + '<div class="bar"><button class="primary" onclick="send()">Send</button><button data-cmd="continue">Continue</button></div>'
    + '<div class="hint">Keys here: space play/pause · n/N next/back · a ask · s skip · f faster · i mode · b brief</div>';
  rest.innerHTML = h;
  const t = document.getElementById('input');
  t.value = draft;
  if (hadFocus) t.focus();
  const l = document.getElementById('log');
  if (atBottom) l.scrollTop = l.scrollHeight;
  const cl = document.getElementById('chatlog');
  cl.scrollTop = cl.scrollHeight;
}
</script></body></html>`;
