// node test/pure.js  — diff ops and diagram layout (diagram compared with the Lua renderer)
const assert = require('assert');
const { execFileSync } = require('child_process');
const path = require('path');
const { diffOps, applyOps, unified } = require('../out/diff');
const { render } = require('../out/diagram');
let fails = 0;
const ok = (c, m) => { if (!c) { fails++; console.log('FAIL: ' + m); } };

// diff ops: random edits round-trip
const words = ['a', 'b', 'foo', 'bar', '  x', '\n', '\n', 'é', '😀', '\t', ' '];
const rnd = (n) => Math.floor(Math.random() * n);
const rtext = () => Array.from({ length: rnd(40) }, () => words[rnd(words.length)]).join('');
for (let i = 0; i < 3000; i++) {
  const a = rtext(), ca = Array.from(a);
  const b = Math.random() < 0.5 ? rtext() : ca.slice(0, rnd(ca.length + 1)).join('') + rtext() + ca.slice(rnd(ca.length + 1)).join('');
  const ops = diffOps(a, b);
  const got = applyOps(a, ops);
  if (got !== b) { ok(false, `round trip ${JSON.stringify(a)} -> ${JSON.stringify(b)} gave ${JSON.stringify(got)}`); break; }
  for (const o of ops) for (const s of [o.del, o.ins]) {
    if (s && (/^[\udc00-\udfff]/.test(s) || /[\ud800-\udbff]$/.test(s))) { ok(false, 'split a surrogate pair'); break; }
  }
}
ok(diffOps('x', 'x').length === 0, 'no ops for identical text');
const u = unified('a\nb\nc\n', 'a\nB\nc\n');
ok(u.includes('-b') && u.includes('+B') && u.startsWith('@@ -1,'), 'unified diff: ' + u);

// diagram: identical to lua/pairup/diagram.lua
const specs = [
  { nodes: [{ id: 'a', label: 'entry' }, { id: 'b', label: 'parse', detail: 'src/app.lua' }, { id: 'c', label: 'store' }, { id: 'e', label: 'error' }],
    edges: [{ from: 'a', to: 'b' }, { from: 'b', to: 'c', label: 'ok' }, { from: 'b', to: 'e' }, { from: 'a', to: 'c' }, { from: 'c', to: 'a', label: 'retry' }] },
  { nodes: [{ id: 'main', label: 'main loop + dev options', detail: 'src/main.cpp' }, { id: 'menu', label: 'MainMenu<Tags...>' },
    { id: 'game', label: 'Game<Tag>' }, { id: 'w', label: 'writing games: engine, recognizer, fading guide, rainbow pen' }, { id: 't', label: 'tests' }],
    edges: [{ from: 'main', to: 'menu' }, { from: 'menu', to: 'game', label: 'picks' }, { from: 'game', to: 'w' }, { from: 'main', to: 'w' }, { from: 't', to: 'game' }] },
];
const root = path.resolve(__dirname, '../../..');
for (const spec of specs) {
  const lua = `vim.opt.rtp:prepend('${root}'); local d = require('pairup.diagram').render(vim.json.decode([==[${JSON.stringify(spec)}]==])); io.write(vim.json.encode(d.lines))`;
  const want = JSON.parse(execFileSync('nvim', ['--headless', '-u', 'NONE', '-c', 'lua ' + lua, '-c', 'q'], { encoding: 'utf8' }));
  const d = render(spec);
  const got = d.cells.map((r) => r.join('').replace(/\s+$/, ''));
  ok(JSON.stringify(got) === JSON.stringify(want), 'diagram differs from lua:\n' + got.join('\n') + '\n---\n' + want.join('\n'));
}
ok(typeof render({ nodes: [{ id: 'x' }], edges: [{ from: 'x', to: 'y' }] }) === 'string', 'unknown node is an error');
console.log(fails ? fails + ' failures' : 'pure ok');
process.exit(fails ? 1 : 0);
