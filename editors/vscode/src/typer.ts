// The typing engine: types a list of ops into a document at the configured speed,
// highlighting what is typed and (briefly) what is about to be deleted.
import * as vscode from 'vscode';
import { Op, applyOps } from './diff';
import { S } from './state';

export interface TypeResult {
  ok: boolean;
  reason: 'done' | 'interrupted' | 'user_modified' | 'mismatch' | 'error';
  typed: number; total: number; message?: string;
}

export const typedDeco = vscode.window.createTextEditorDecorationType({
  backgroundColor: new vscode.ThemeColor('diffEditor.insertedTextBackground'),
});
export const deleteDeco = vscode.window.createTextEditorDecorationType({
  backgroundColor: new vscode.ThemeColor('diffEditor.removedTextBackground'),
});

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const cps = () => Math.max(1, S.wpm) * (S.mult || 1) * 5 / 60;

/** Next chunk of `s` from index i with n characters; indentation after a newline is free. */
function take(s: string, i: number, n: number): [string, number] {
  let j = i;
  while (n > 0 && j < s.length) {
    const c = s.charCodeAt(j);
    j += c >= 0xd800 && c <= 0xdbff ? 2 : 1;
    n--;
    if (c === 10) while (j < s.length && (s[j] === ' ' || s[j] === '\t')) j++;
  }
  return [s.slice(i, j), j];
}

function editorsFor(doc: vscode.TextDocument) {
  return vscode.window.visibleTextEditors.filter((e) => e.document === doc);
}

export interface Job {
  doc: vscode.TextDocument;
  typed: number; total: number;
  cancel?: { kind: 'skip' } | { kind: 'abort'; reason: TypeResult['reason']; message?: string };
  wake?: () => void;
}

export let current: Job | undefined;

function decorate(doc: vscode.TextDocument, deco: vscode.TextEditorDecorationType, ranges: vscode.Range[]) {
  for (const e of editorsFor(doc)) e.setDecorations(deco, ranges);
}

export function clearTyped() {
  for (const e of vscode.window.visibleTextEditors) e.setDecorations(typedDeco, []);
}

/** Type `ops` (offsets into the document's current text) into `doc`. */
export function start(doc: vscode.TextDocument, ops: Op[], opts: { fast?: number; onDone: (r: TypeResult) => void }) {
  const job: Job = { doc, typed: 0, total: ops.reduce((n, o) => n + o.ins.length, 0) };
  current = job;
  clearTyped();
  run(job, ops, opts.fast || 0).then(
    (res) => { if (current === job) current = undefined; opts.onDone(res); },
    (err) => { if (current === job) current = undefined; opts.onDone({ ok: false, reason: 'error', typed: job.typed, total: job.total, message: String(err) }); },
  );
  return job;
}

async function run(job: Job, ops: Op[], fast: number): Promise<TypeResult> {
  const doc = job.doc;
  const snapshot = doc.getText();
  const wasDirty = doc.isDirty;
  let version = doc.version;
  let shift = 0;
  const result = (ok: boolean, reason: TypeResult['reason'], message?: string): TypeResult =>
    ({ ok, reason, typed: job.typed, total: job.total, message });

  const apply = async (fn: (we: vscode.WorkspaceEdit) => void) => {
    const we = new vscode.WorkspaceEdit();
    fn(we);
    const ok = await vscode.workspace.applyEdit(we);
    version = doc.version;
    if (!ok) throw new Error('the editor refused the edit');
  };
  const follow = (pos: vscode.Position) => {
    for (const e of editorsFor(doc)) {
      e.selection = new vscode.Selection(pos, pos);
      e.revealRange(new vscode.Range(pos, pos), vscode.TextEditorRevealType.InCenterIfOutsideViewport);
    }
  };
  const restore = async (reason: TypeResult['reason'], message?: string) => {
    await apply((we) => we.replace(doc.uri, new vscode.Range(doc.positionAt(0), doc.positionAt(doc.getText().length)), snapshot));
    decorate(doc, typedDeco, []);
    if (!wasDirty) await doc.save();
    return result(false, reason, message);
  };
  // the user typed into this document since our last edit
  const touched = () => doc.version !== version;

  for (let i = 0; i < ops.length; i++) {
    const op = ops[i];
    const off = op.off + shift; // where this op starts in the current text (fixed while it runs)
    if (doc.getText(new vscode.Range(doc.positionAt(off), doc.positionAt(off + op.del.length))) !== op.del) {
      return result(false, 'mismatch');
    }
    const startPos = doc.positionAt(off);
    let k = 0; // characters of op.ins typed so far
    let phase: 'del' | 'type' = op.del.length ? 'del' : 'type';
    let wait = Math.min(900, 250 + op.del.length * 3);
    if (phase === 'del') {
      decorate(doc, deleteDeco, [new vscode.Range(startPos, doc.positionAt(off + op.del.length))]);
      follow(startPos);
    }
    const del = () => apply((we) => we.delete(doc.uri, new vscode.Range(doc.positionAt(off), doc.positionAt(off + op.del.length))));
    let budget = 0, last = Date.now();
    for (;;) {
      if (job.cancel) {
        decorate(doc, deleteDeco, []);
        if (job.cancel.kind === 'abort') return restore(job.cancel.reason, job.cancel.message);
        // skip: finish this op and apply the rest at once
        if (phase === 'del') await del();
        const rest = op.ins.slice(k);
        if (rest) await apply((we) => we.insert(doc.uri, doc.positionAt(off + k), rest));
        job.typed += rest.length;
        shift += op.ins.length - op.del.length;
        const restOps = ops.slice(i + 1).map((o) => ({ ...o, off: o.off + shift }));
        if (restOps.length) {
          const text = doc.getText();
          const out = applyOps(text, restOps);
          await apply((we) => we.replace(doc.uri, new vscode.Range(doc.positionAt(0), doc.positionAt(text.length)), out));
          for (const o of restOps) job.typed += o.ins.length;
        }
        return result(true, 'done');
      }
      if (touched()) { decorate(doc, deleteDeco, []); return result(false, 'user_modified'); }
      const now = Date.now();
      const dt = Math.min(250, now - last);
      last = now;
      if (!S.playing && !fast) { await sleep(30); continue; }
      if (phase === 'del') {
        if (fast > 0) wait = 0;
        wait -= dt;
        if (wait > 0) { await sleep(16); continue; }
        decorate(doc, deleteDeco, []);
        await del();
        phase = 'type';
        budget = 0;
        continue;
      }
      if (k >= op.ins.length) break;
      let chunk: string, nk: number;
      if (fast > 0) {
        [chunk, nk] = take(op.ins, k, fast);
        fast = Math.max(0, fast - chunk.length);
      } else {
        budget += dt / 1000 * cps();
        const n = Math.floor(budget);
        if (n < 1) { await sleep(16); continue; }
        budget -= n;
        [chunk, nk] = take(op.ins, k, n);
      }
      await apply((we) => we.insert(doc.uri, doc.positionAt(off + k), chunk));
      k = nk;
      job.typed += chunk.length;
      const end = doc.positionAt(off + k);
      decorate(doc, typedDeco, [new vscode.Range(startPos, end)]);
      follow(end);
      if (!fast) await sleep(16);
    }
    shift += op.ins.length - op.del.length;
  }
  return result(true, 'done');
}

/** Type everything that's left instantly. */
export function skip(): boolean {
  if (!current) return false;
  current.cancel = { kind: 'skip' };
  return true;
}

/** Abort the current job and restore the document. */
export function abort(reason: TypeResult['reason'] = 'interrupted', message?: string): boolean {
  if (!current) return false;
  current.cancel = { kind: 'abort', reason, message };
  return true;
}
