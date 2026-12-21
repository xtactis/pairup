"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Panel = void 0;
// The pairup side panel: status, tour notes + diagram, plan, activity and chat.
const vscode = require("vscode");
const core_1 = require("./core");
const state_1 = require("./state");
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
                loc: `${this.p.relpath(st.path)}:${st.s}${st.e !== st.s ? '-' + st.e : ''}`,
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
            diagram: state_1.S.diagram ? {
                title: state_1.S.diagram.spec.title || '', cells: state_1.S.diagram.render.cells, boxes: state_1.S.diagram.render.boxes,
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
                toggle: () => p.toggle(), ask: () => p.ask(), continue: () => p.continue(), next: () => p.next(),
                prev: () => p.prev(), skip: () => p.skip(), faster: () => p.faster(), normal: () => p.normalSpeed(),
                mode: () => p.switchMode(), brief: () => p.brief(), end: () => p.endSession(), attach: () => p.claim(),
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
  pre.diagram { font-family: var(--vscode-editor-font-family); font-size: 11px; line-height: 1.25; overflow-x: auto; margin: 0; }
  pre.diagram span.box { cursor: pointer; }
  pre.diagram span.dim { color: var(--vscode-descriptionForeground); }
  pre.diagram span.seen { background: var(--vscode-diffEditor-insertedTextBackground); }
  pre.diagram span.cur { background: var(--vscode-editor-findMatchHighlightBackground); color: var(--vscode-editor-foreground); font-weight: 600; }
  #chatlog { max-height: 30vh; overflow-y: auto; }
  .msg { margin: 6px 0; }
  .msg .who { font-size: 11px; font-weight: 600; }
  .msg.you .who { color: var(--vscode-terminal-ansiGreen); }
  .msg.system { color: var(--vscode-descriptionForeground); font-size: 12px; }
  .msg p { margin: 2px 0; }
  textarea { width: 100%; box-sizing: border-box; min-height: 52px; resize: vertical; background: var(--vscode-input-background);
    color: var(--vscode-input-foreground); border: 1px solid var(--vscode-input-border, transparent); font-family: inherit; padding: 4px; }
  .hint { font-size: 11px; color: var(--vscode-descriptionForeground); margin-top: 3px; }
</style></head>
<body>
<div id="app"><p class="muted">No pairup session in this window. Ask your agent to start one, or attach a waiting one.</p>
<div class="bar"><button data-cmd="attach">Attach a session…</button></div></div>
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
function diagram(d) {
  const owner = [];
  for (const [id, b] of Object.entries(d.boxes)) {
    for (let r = b.r; r < b.r + b.h; r++) for (let c = b.c; c < b.c + b.w; c++) {
      (owner[r] ||= [])[c] = { id, dim: b.dimFrom && r > b.r + b.dimFrom - 1 && r < b.r + b.h - 1 };
    }
  }
  const seen = new Set(d.seen);
  const rows = d.cells.map((row, r) => {
    let html = '', cur = null, buf = '';
    const flush = () => {
      if (!buf) return;
      if (!cur) html += esc(buf);
      else {
        const cls = ['box', cur.id === d.current ? 'cur' : seen.has(cur.id) ? 'seen' : '', cur.dim ? 'dim' : ''].join(' ');
        html += '<span class="' + cls + '" data-node="' + esc(cur.id) + '">' + esc(buf) + '</span>';
      }
      buf = '';
    };
    row.forEach((ch, c) => {
      const o = owner[r] && owner[r][c];
      const k = o ? o.id + (o.dim ? '/d' : '') : null;
      const ck = cur ? cur.id + (cur.dim ? '/d' : '') : null;
      if (k !== ck) { flush(); cur = o || null; }
      buf += ch;
    });
    flush();
    return html.replace(/\\s+$/, '');
  });
  return '<h3>' + esc(d.title || 'diagram') + '</h3><pre class="diagram">' + rows.join('\\n') + '</pre>';
}
function render() {
  const app = document.getElementById('app');
  const draft = document.getElementById('input')?.value || '';
  const hadFocus = document.activeElement && document.activeElement.id === 'input';
  const logEl = document.getElementById('log');
  const atBottom = !logEl || logEl.scrollTop + logEl.clientHeight >= logEl.scrollHeight - 4;
  if (!S || !S.session) {
    app.innerHTML = '<p class="muted">No pairup session in this window. Ask your agent to start one, or attach a waiting one.</p>'
      + '<div class="bar"><button data-cmd="attach">Attach a session…</button></div>';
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
  if (S.diagram) h += diagram(S.diagram);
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
  h += '</div><textarea id="input" placeholder="Message the agent (Enter to send, Shift+Enter for a new line)"></textarea>'
    + '<div class="bar"><button class="primary" onclick="send()">Send</button><button data-cmd="continue">Continue</button></div>'
    + '<div class="hint">Keys here: space play/pause · n/N next/back · a ask · s skip · f faster · i mode · b brief</div>';
  app.innerHTML = h;
  const t = document.getElementById('input');
  t.value = draft;
  if (hadFocus) t.focus();
  const l = document.getElementById('log');
  if (atBottom) l.scrollTop = l.scrollHeight;
  const cl = document.getElementById('chatlog');
  cl.scrollTop = cl.scrollHeight;
}
</script></body></html>`;
