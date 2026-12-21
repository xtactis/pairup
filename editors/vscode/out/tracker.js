"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.setup = setup;
exports.baseline = baseline;
exports.baselineAll = baselineAll;
exports.forget = forget;
exports.diskState = diskState;
exports.onPause = onPause;
exports.collect = collect;
exports.withChanges = withChanges;
// Tracks changes the agent didn't make itself, so it can be told about them:
// edits in open documents (saved or not), and files changed on disk outside the
// editor while the agent was paused.
const child_process_1 = require("child_process");
const fs = require("fs");
const path = require("path");
const vscode = require("vscode");
const diff_1 = require("./diff");
const state_1 = require("./state");
const typer = require("./typer");
const base = new Map();
let diskSnap;
const MAX_FILE = 6000, MAX_TOTAL = 20000;
const IGNORE = [
    /__pycache__\//, /\.py[co]$/, /\.pytest_cache\//, /\.mypy_cache\//, /\.ruff_cache\//, /\.egg-info\//,
    /^\.venv\//, /\/\.venv\//, /node_modules\//, /^target\//, /^build\//, /^dist\//, /\.o$/, /\.class$/,
    /\.tsbuildinfo$/, /^coverage\//, /^\.coverage$/, /^\.next\//, /^\.cache\//, /^zig-cache\//, /^\.zig-cache\//,
];
let relpath = (p) => p;
let event = () => { };
let stateDir = () => '';
function setup(deps) {
    ({ relpath, event, stateDir } = deps);
}
const isFile = (d) => d.uri.scheme === 'file' && !d.isClosed;
function baseline(doc) {
    if (isFile(doc))
        base.set(doc.uri.toString(), { text: doc.getText(), version: doc.version });
}
function baselineAll() {
    for (const d of vscode.workspace.textDocuments)
        baseline(d);
}
function forget(doc) { base.delete(doc.uri.toString()); }
function gitRoot(dir) {
    try {
        return (0, child_process_1.execFileSync)('git', ['-C', dir, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim() || undefined;
    }
    catch {
        return undefined;
    }
}
/** path -> "mtime:size" for every file git reports as changed or untracked. */
function diskState() {
    const st = new Map();
    const root = state_1.S.cwd && gitRoot(state_1.S.cwd);
    if (!root)
        return st;
    let out = '';
    try {
        out = (0, child_process_1.execFileSync)('git', ['-C', root, 'status', '--porcelain=v1', '-z', '--untracked-files=all'], { encoding: 'utf8' });
    }
    catch {
        return st;
    }
    const entries = out.split('\0').filter(Boolean);
    const sdir = stateDir();
    for (let i = 0; i < entries.length; i++) {
        const e = entries[i];
        const code = e.slice(0, 2), rel = e.slice(3);
        if (code.includes('R') || code.includes('C'))
            i++;
        const abs = path.join(root, rel);
        if ((sdir && abs.startsWith(sdir + '/')) || IGNORE.some((re) => re.test(rel)))
            continue;
        try {
            const s = fs.statSync(abs);
            st.set(abs, `${s.mtimeMs}:${s.size}`);
        }
        catch {
            st.set(abs, 'deleted');
        }
    }
    return st;
}
function diskDiff(a, b) {
    const out = [];
    for (const [p, v] of b)
        if (a.get(p) !== v)
            out.push(p);
    for (const p of a.keys())
        if (!b.has(p))
            out.push(p);
    return out.sort();
}
function onPause() {
    baselineAll();
    diskSnap = diskState();
}
/** Everything the user changed since it was last reported; undefined if nothing. */
function collect() {
    const typing = typer.current;
    const parts = [], files = [];
    let total = 0;
    for (const doc of vscode.workspace.textDocuments) {
        const key = doc.uri.toString();
        const b = base.get(key);
        if (!b || !isFile(doc) || (typing && typing.doc === doc) || doc.version === b.version)
            continue;
        const now = doc.getText();
        if (now !== b.text) {
            const rel = relpath(doc.uri.fsPath);
            let d = (0, diff_1.unified)(b.text, now);
            if (d.length > MAX_FILE)
                d = d.slice(0, MAX_FILE) + '\n… (diff truncated; re-read the file)\n';
            if (total + d.length > MAX_TOTAL)
                d = '(diff omitted for length; re-read the file)\n';
            total += d.length;
            parts.push(`${rel} (${doc.isDirty ? 'unsaved' : 'saved'} in the editor)\n\`\`\`diff\n${d}\`\`\``);
            files.push(rel);
        }
        base.set(key, { text: now, version: doc.version });
    }
    if (diskSnap) {
        const changed = diskDiff(diskSnap, diskState());
        diskSnap = undefined;
        const extra = changed.map(relpath).filter((r) => !files.includes(r));
        if (extra.length) {
            parts.push('Changed on disk outside the editor (re-read before relying on them):\n  ' + extra.join('\n  '));
            files.push(...extra);
        }
    }
    if (!parts.length)
        return undefined;
    event('↳', 'told the agent about your changes: ' + files.join(', '), 'user');
    return 'While you were paused, the user made these changes themselves:\n\n' + parts.join('\n\n')
        + '\n\nTreat them as intentional: build on them and do not revert them unless the user asks. '
        + 'Your view of these files is now outdated; re-read before editing near these changes.';
}
function withChanges(text) {
    const r = collect();
    return r ? (text ? text + '\n\n' : '') + r : text;
}
