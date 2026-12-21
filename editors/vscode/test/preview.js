// node test/preview.js out.html — the side panel with a sample tour state, for eyeballing (no VS Code needed)
const fs = require('fs');
const { render } = require('../out/diagram');
// load out/panel.js with a stub `vscode` module, for its HTML templates
const Module = require('module');
const load = Module._load;
const stub = new Proxy(function () {}, { get: () => stub, apply: () => stub, construct: () => stub });
Module._load = function (req, ...a) { return req === 'vscode' ? stub : load.call(this, req, ...a); };
const { templates } = require('../out/panel.js');
Module._load = load;
// usage: node test/preview.js out.html [panel|diagram] [zoom clicks: in,in,fit...]
const which = process.argv[3] || 'panel', clicks = (process.argv[4] || '').split(',').filter(Boolean);
const html = which === 'diagram' ? templates.diagram : templates.panel;
const spec = {
  title: 'notes add: CLI to disk',
  nodes: [
    { id: 'cli', label: 'main() argparse', detail: 'notes/cli.py' },
    { id: 'cfg', label: 'load_config()', detail: 'notes/config.py' },
    { id: 'add', label: 'NoteStore.add', detail: 'notes/store.py' },
    { id: 'note', label: 'Note dataclass', detail: 'notes/store.py' },
    { id: 'app', label: '_append with lock', detail: 'notes/store.py' },
    { id: 'disk', label: 'notes.jsonl on disk', detail: '~/.notes or $NOTES_HOME' },
  ],
  edges: [
    { from: 'cli', to: 'cfg', label: 'path' }, { from: 'cli', to: 'add', label: 'text' }, { from: 'cfg', to: 'add' },
    { from: 'add', to: 'note', label: 'builds' }, { from: 'add', to: 'app' }, { from: 'app', to: 'disk', label: 'append' },
    { from: 'app', to: 'add', label: 'retry' },
  ],
};
const d = render(spec);
const state = {
  session: 'k7qf', title: 'Adding a note', mode: 'tour', status: '📖 YOUR TURN — next when you are done reading  tour  #k7qf',
  playing: true, waiting: true, finished: false, ended: false,
  plan: [{ id: '1', title: 'CLI entry', files: [], status: 'done' }, { id: '2', title: 'Where the file lives', files: [], status: 'done' },
    { id: '3', title: 'NoteStore.add', files: [], status: 'active' }, { id: '4', title: 'Locking and the write', files: [], status: 'pending' }],
  touched: [], log: [{ icon: '◇', text: 'diagram: notes add (6 nodes)', kind: 'title' }, { icon: '📍', text: '3. notes/store.py:24-28  — NoteStore.add', kind: 'active' }],
  chat: [{ who: 'you', html: '<p>📎 notes/store.py:24-28</p><pre><code>def add(self, text):\n    ...</code></pre><p>why does add read every note?</p>', text: '' }],
  attachment: { label: 'notes/store.py:30-41', lines: 12, preview: 'def _append(self, note):\n    with self.lock:\n        ...' },
  notes: { n: 3, of: 4, title: 'NoteStore.add builds the record', loc: 'notes/store.py:24-28  · vs main: +6 −2',
    html: '<p><code>add(text)</code> reads every note to pick the next id, then hands the record to <code>_append</code>.</p>', hint: 'next when you are done · back · ask' },
  diagram: { id: 1, title: spec.title, width: d.width, height: d.height, boxes: d.boxes, edges: d.edges, current: 'add', seen: ['cli', 'cfg'] },
};
const theme = `<style>body{background:#181818;--vscode-font-family:system-ui,sans-serif;--vscode-font-size:13px;--vscode-foreground:#cccccc;
--vscode-descriptionForeground:#9d9d9d;--vscode-editorWidget-background:#202020;--vscode-widget-border:#3c3c3c;--vscode-sideBar-background:#181818;
--vscode-focusBorder:#0078d4;--vscode-button-background:#0078d4;--vscode-button-foreground:#ffffff;--vscode-button-secondaryBackground:#313131;
--vscode-button-secondaryForeground:#cccccc;--vscode-testing-iconPassed:#73c991;--vscode-panel-border:#2b2b2b;--vscode-textLink-foreground:#4daafc;
--vscode-editor-font-family:monospace;--vscode-input-background:#313131;--vscode-input-foreground:#ccc;width:auto}</style>
<script>window.acquireVsCodeApi=()=>{let st;return {postMessage(){},getState:()=>st,setState:(v)=>{st=v}}};</script>`;
const post = which === 'diagram' ? { diagram: state.diagram } : state;
const click = clicks.map((z) => `document.querySelector('[data-z="${z}"]').click();`).join('');
const out = html.replace('</head>', theme + '</head>')
  .replace('</body>', `<script>window.addEventListener('message',()=>{${click}});`
    + `window.postMessage({type:'state',state:${JSON.stringify(post)}},'*');</script></body>`);
fs.writeFileSync(process.argv[2], out);
