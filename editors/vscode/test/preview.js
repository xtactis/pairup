// node test/preview.js out.html — the side panel with a sample tour state, for eyeballing (no VS Code needed)
const fs = require('fs');
const { render } = require('../out/diagram');
const src = fs.readFileSync(require.resolve('../out/panel.js'), 'utf8');
const m = src.match(/const HTML = (?:\/\* html \*\/ )?(`[\s\S]*?`);\n/);
const html = new Function('return ' + m[1])();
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
--vscode-editor-font-family:monospace;--vscode-input-background:#313131;--vscode-input-foreground:#ccc;width:380px}</style>
<script>window.acquireVsCodeApi=()=>({postMessage(){}});</script>`;
const out = html.replace('</head>', theme + '</head>')
  .replace('</body>', `<script>window.postMessage({type:'state',state:${JSON.stringify(state)}},'*')</script></body>`);
fs.writeFileSync(process.argv[2], out);
