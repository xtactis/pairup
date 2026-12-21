// The session: the gate every agent call passes through, the editor tools, the tour,
// and the user's commands. Counterpart of lua/pairup/{init,tools,tour}.lua.
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import * as vscode from 'vscode';
import { Attention, fmt } from './attention';
import * as Dg from './diagram';
import { diffOps, Op } from './diff';
import * as P from './prompt';
import { Conn, Server } from './server';
import { reset, Review, S, Selection, Stop } from './state';
import * as tracker from './tracker';
import * as typer from './typer';

type Reply = (text: string, isError?: boolean) => void;

const FREE = new Set(['narrate', 'say', 'done', 'log_decision']); // never held by a pause
const MUTATING = new Set(['edit', 'write']);
// these take over the screen (typing, a stop, the chat): one at a time
const SERIAL = new Set(['edit', 'write', 'show', 'say', 'done']);

export const focusDeco = vscode.window.createTextEditorDecorationType({
  isWholeLine: true,
  backgroundColor: new vscode.ThemeColor('editor.rangeHighlightBackground'),
  overviewRulerColor: new vscode.ThemeColor('editorInfo.foreground'),
  overviewRulerLane: vscode.OverviewRulerLane.Left,
});
export const stopDeco = vscode.window.createTextEditorDecorationType({
  isWholeLine: true,
  backgroundColor: new vscode.ThemeColor('editor.findMatchHighlightBackground'),
  borderColor: new vscode.ThemeColor('editorInfo.foreground'),
  borderStyle: 'solid',
  borderWidth: '0 0 0 2px',
  overviewRulerColor: new vscode.ThemeColor('editorInfo.foreground'),
  overviewRulerLane: vscode.OverviewRulerLane.Full,
});

/** A short note on what a review stop compares: " · vs main: +3 −1". */
export function reviewTag(rv: Review): string {
  if (rv.status === 'unchanged') return `  · unchanged since ${rv.base}`;
  if (rv.status === 'added') return `  · new since ${rv.base}`;
  if (rv.status === 'deleted') return `  · deleted since ${rv.base}`;
  if (!rv.hunks) return `  · changed since ${rv.base}`;
  return `  · vs ${rv.base}: +${rv.added} −${rv.removed}`;
}

export class Pairup {
  render: () => void = () => {};
  revealPanel: (focusChat?: boolean) => void = () => {};
  briefChanged = new vscode.EventEmitter<vscode.Uri>();
  private decos = new Map<vscode.TextEditorDecorationType, { uri: string; ranges: vscode.Range[] }>();
  private interrupted?: { key: string; typed: number };
  private showFinish?: (text: string) => void;
  attention: Attention;
  /** text of the pairup-base: documents (the old versions shown in review diffs) */
  baseDocs = new Map<string, string>();
  lastNotice?: string;

  constructor(public server: Server, private out: vscode.OutputChannel) {
    tracker.setup({ relpath: (p) => this.relpath(p), event: (i, t, k) => this.event(i, t, k), stateDir: () => this.stateDir() });
    vscode.window.onDidChangeVisibleTextEditors(() => this.reapplyDecos());
    vscode.workspace.onDidOpenTextDocument((d) => { if (S.session) setTimeout(() => tracker.baseline(d), 0); });
    vscode.workspace.onDidCloseTextDocument((d) => tracker.forget(d));
    this.attention = new Attention({
      next: () => this.next(),
      openChat: () => this.ask(),
      end: () => this.endSession(),
      render: () => this.render(),
      event: (i, t, k) => this.event(i, t, k),
    });
    this.handlers();
  }

  // helpers ---------------------------------------------------------------------
  log(m: string) { this.out.appendLine(m); }
  config<T>(k: string): T | undefined { return vscode.workspace.getConfiguration('pairup').get<T>(k); }

  relpath(p: string): string {
    const r = S.cwd ? path.relative(S.cwd, p) : p;
    return r && !r.startsWith('..') && !path.isAbsolute(r) ? r : p;
  }

  abspath(p?: string): string | undefined {
    if (!p) return undefined;
    p = p.replace(/^~(?=\/|$)/, os.homedir());
    return path.normalize(path.isAbsolute(p) ? p : path.join(S.cwd || process.cwd(), p));
  }

  stateDir(): string {
    const d = process.env.PAIRUP_STATE_DIR
      || path.join(process.env.XDG_STATE_HOME || path.join(os.homedir(), '.local', 'state'), 'pairup');
    fs.mkdirSync(d, { recursive: true });
    return d;
  }

  decisionsFile(): string {
    const d = path.join(this.stateDir(), 'sessions', S.session || 'unknown');
    fs.mkdirSync(d, { recursive: true });
    return path.join(d, 'decisions.md');
  }

  event(icon: string, text: string, kind = 'tool') {
    S.log.push({ icon, text, kind });
    if (S.log.length > 500) S.log.splice(0, S.log.length - 500);
    this.render();
  }

  chatAppend(who: 'you' | 'agent' | 'system', text: string) {
    const msg = { who, text: text.trim() } as { who: typeof who; text: string; html?: string };
    S.chat.push(msg);
    markdown(msg.text).then((h) => { msg.html = h; this.render(); });
    this.render();
  }

  key(cmd: string, fallback: string): string {
    const k: Record<string, string> = {
      toggle: 'Ctrl+Alt+P P', ask: 'Ctrl+Alt+P A', next: 'Ctrl+Alt+P N', prev: 'Ctrl+Alt+P Shift+N',
      mode: 'Ctrl+Alt+P I', end: 'Ctrl+Alt+P X', brief: 'Ctrl+Alt+P B',
    };
    return k[cmd] || fallback;
  }

  statusLine(): string {
    const tour = S.mode === 'tour';
    const st = !S.session ? '— no session'
      : S.ended ? '■ ENDED'
      : S.disconnected ? '⚠ AGENT DISCONNECTED'
      : !S.started ? (S.playing ? '▶ STARTING' : '⏸ READY — press play')
      : S.showWaiter ? '📖 YOUR TURN — next when you are done reading'
      : S.finished ? '✔ DONE — ask a follow-up or end'
      : S.chatWaiter ? '💬 WAITING FOR YOU'
      : S.quiet ? `⚠ AGENT QUIET ${fmt(this.attention.minutesQuiet())} — it may have stopped; ask it, or end the session`
      : !S.playing ? (S.held.length ? '⏸ PAUSED (agent waiting)' : '⏸ PAUSED')
      : tour ? '… PREPARING' : '▶ WORKING';
    const speed = tour ? 'tour' : S.mult > 1 ? `${S.wpm}wpm ×${S.mult}` : `${S.wpm}wpm`;
    return `${st}  ${speed}  ${S.session ? '#' + S.session : ''}`;
  }

  inPlan(rel: string): boolean {
    if (!S.plan.length) return true;
    for (const it of S.plan) for (let f of it.files || []) {
      f = f.replace(/^\.\//, '').replace(/\/$/, '');
      const fr = this.relpath(this.abspath(f)!);
      if (rel === fr || rel.startsWith(fr + '/')) return true;
    }
    return false;
  }

  setDeco(deco: vscode.TextEditorDecorationType, doc: vscode.TextDocument | undefined, ranges: vscode.Range[]) {
    for (const e of vscode.window.visibleTextEditors) e.setDecorations(deco, []);
    if (!doc) { this.decos.delete(deco); return; }
    this.decos.set(deco, { uri: doc.uri.toString(), ranges });
    for (const e of vscode.window.visibleTextEditors) if (e.document === doc) e.setDecorations(deco, ranges);
  }

  private reapplyDecos() {
    for (const [deco, d] of this.decos) {
      for (const e of vscode.window.visibleTextEditors) if (e.document.uri.toString() === d.uri) e.setDecorations(deco, d.ranges);
    }
  }

  async openDoc(p: string): Promise<vscode.TextDocument> {
    return vscode.workspace.openTextDocument(vscode.Uri.file(p));
  }

  async showDoc(doc: vscode.TextDocument, column: vscode.ViewColumn): Promise<vscode.TextEditor> {
    return vscode.window.showTextDocument(doc, { viewColumn: column, preserveFocus: true, preview: false });
  }

  // the gate --------------------------------------------------------------------
  private mayRun(name: string) {
    return S.playing || FREE.has(name) || (S.answering && !MUTATING.has(name));
  }

  flushHeld() {
    const held = S.held;
    S.held = [];
    for (const f of held) f();
  }

  /** Run one editor tool call from the agent. */
  call(name: string, args: any, reply: Reply) {
    if (S.ended) return reply(P.ended);
    this.attention.activity(false); // a call arrived: the agent is not quiet
    {
      const answer = reply;
      reply = (text, err) => {
        this.attention.activity(SERIAL.has(name)); // answered: the agent gets to think now
        answer(text, err);
      };
    }
    if (SERIAL.has(name)) {
      if (S.waiting) { S.waitQueue.push(() => this.call(name, args, reply)); return; }
      S.waiting = true;
      const inner = reply;
      reply = (text, err) => {
        S.waiting = false;
        inner(text, err);
        const nxt = S.waitQueue.shift();
        if (nxt) setTimeout(nxt, 0);
      };
    }
    if (S.mode === 'tour' && MUTATING.has(name)) {
      return reply('Tour mode is read-only: you explain, you do not change files. If the user wants this '
        + 'change made, they will switch you to implement mode.', true);
    }
    if (S.mode !== 'tour' && name === 'show') {
      return reply(`show is for tour mode. In implement mode, read with ${P.tool('read')} and narrate.`, true);
    }
    const tryRun = () => {
      if (S.ended) return reply(P.ended);
      if (S.inbox !== undefined && name !== 'narrate' && name !== 'log_decision') {
        const m = S.inbox, raw = S.inboxRaw;
        S.inbox = undefined; S.inboxRaw = false;
        if (name === 'say' || name === 'done') {
          const said = String(args.message || args.summary || '').trim();
          if (said) { this.chatAppend('agent', said); this.event(name === 'say' ? '💬' : '✔', said, 'agent'); }
          return reply(tracker.withChanges(raw ? m : 'The user says:\n\n' + m));
        }
        if (raw) return reply(tracker.withChanges(m) + P.NOT_RUN);
        return reply(tracker.withChanges(P.interrupted(m)));
      }
      if (!this.mayRun(name)) { S.held.push(tryRun); this.render(); return; }
      let report = tracker.collect();
      let out = reply;
      if (report) {
        if (MUTATING.has(name)) return reply(report + P.NOT_RUN);
        const r = report;
        out = (text, err) => reply((text || '') + '\n\n' + r, err);
      }
      const f = (this.tools as any)[name] as ((a: any, r: Reply) => unknown) | undefined;
      if (!f) return out('Unknown tool ' + name, true);
      Promise.resolve().then(() => f.call(this, args || {}, out)).catch((e) => {
        this.log(`tool ${name}: ${e?.stack || e}`);
        out(`Internal error in pairup tool ${name}: ${e}`, true);
      });
    };
    tryRun();
  }

  // commands --------------------------------------------------------------------
  need(): boolean {
    if (S.session && !S.ended) return true;
    this.lastNotice = 'no pairup session in this window; ask your agent to start one, or run "pairup: Attach"';
    vscode.window.showWarningMessage('pairup: ' + this.lastNotice);
    return false;
  }

  play() {
    if (!this.need()) return;
    S.playing = true; S.started = true;
    this.attention.activity(false);
    this.event('▶', 'playing', 'title');
    this.flushHeld();
    this.render();
  }

  pause() {
    if (!this.need()) return;
    S.playing = false; S.answering = false;
    tracker.onPause();
    this.event('⏸', 'paused — look around, change things; the agent will be told what you changed', 'title');
  }

  toggle() { if (S.playing) this.pause(); else this.play(); }

  /** The code selected in the active text editor, if any (whole lines are reported, the text is what is selected). */
  selectionOf(ed: vscode.TextEditor | undefined = vscode.window.activeTextEditor): Selection | undefined {
    if (!ed || ed.selection.isEmpty) return undefined;
    const doc = ed.document;
    if (doc.uri.scheme !== 'file' && doc.uri.scheme !== 'untitled') return undefined;
    const r = ed.selection;
    // a selection that ends at the start of a line does not include that line
    const endLine = r.end.character === 0 && r.end.line > r.start.line ? r.end.line : r.end.line + 1;
    return {
      rel: doc.uri.scheme === 'file' ? this.relpath(doc.uri.fsPath) : '(unsaved buffer)',
      s: r.start.line + 1, e: endLine, text: doc.getText(r), lang: doc.languageId === 'plaintext' ? '' : doc.languageId,
    };
  }

  /** Pause and chat. fromEditor: attach the code selected in the editor to the next message. */
  ask(fromEditor = true) {
    if (!this.need()) return;
    const sel = fromEditor ? this.selectionOf() : undefined;
    if (S.playing) this.pause();
    if (sel) S.attachment = sel;
    S.chatting = true;
    this.revealPanel(true);
    this.render();
  }

  /** What the active editor shows of a review stop, for the test hook. */
  private reviewState() {
    const tab = vscode.window.tabGroups.activeTabGroup.activeTab;
    const input = tab?.input;
    if (!(input instanceof vscode.TabInputTextDiff)) return null;
    const original = vscode.workspace.textDocuments.find((d) => d.uri.toString() === input.original.toString());
    const modified = vscode.workspace.textDocuments.find((d) => d.uri.toString() === input.modified.toString());
    return {
      label: tab!.label, originalScheme: input.original.scheme, original: original?.getText() ?? null,
      modifiedScheme: input.modified.scheme, modified: modified?.getText() ?? null,
    };
  }

  detach() { S.attachment = undefined; this.render(); }

  userMessage(text: string) {
    text = text.trim();
    if (!text) return;
    const sel = S.attachment;
    S.attachment = undefined;
    if (!sel) {
      this.chatAppend('you', text);
      this.event('»', text, 'user');
      return this.deliver(text);
    }
    const shown = sel.text.split('\n');
    const code = shown.length > 20 ? shown.slice(0, 20).join('\n') + '\n…' : sel.text;
    let fence = '```';
    while (code.includes(fence)) fence += '`';
    this.chatAppend('you', `📎 ${sel.rel}:${sel.s}-${sel.e}\n\n${fence}${sel.lang}\n${code}\n${fence}\n\n${text}`);
    this.event('»', `📎 ${sel.rel}:${sel.s}-${sel.e}\n${text}`, 'user');
    this.deliver(P.selection(sel, text));
  }

  deliver(text: string, raw = false) {
    if (!raw) S.answering = true;
    if (S.chatWaiter) {
      const w = S.chatWaiter;
      S.chatWaiter = undefined;
      this.render();
      return w(tracker.withChanges(raw ? text : 'The user replies:\n\n' + text), raw);
    }
    if (typer.current) { typer.abort('interrupted', tracker.withChanges(text)); return; }
    if (S.inbox !== undefined) { S.inbox += '\n\n' + text; S.inboxRaw = S.inboxRaw && raw; }
    else { S.inbox = text; S.inboxRaw = raw; }
    if (S.held.length) return this.flushHeld();
    if (!raw) this.chatAppend('system', 'Queued: the agent gets this at its next step in the editor.');
  }

  continue() {
    S.chatting = false;
    if (S.showWaiter) { this.play(); return S.showWaiter(); }
    if (S.chatWaiter && !S.finished) {
      const w = S.chatWaiter;
      S.chatWaiter = undefined;
      w(tracker.withChanges(S.mode === 'tour' ? P.contTour : P.cont));
    }
    this.play();
  }

  next() {
    if (!this.need()) return;
    if (!S.playing) this.play();
    if (S.stopView !== undefined) return this.renderStop(S.stopView + 1);
    if (S.showWaiter) return S.showWaiter();
    if (S.finished) return void vscode.window.showInformationMessage('pairup: the tour is over; ask a follow-up, switch modes or end the session');
    if (S.chatWaiter) return this.continue();
    vscode.window.setStatusBarMessage('pairup: the agent is preparing the next stop', 3000);
  }

  prev() {
    if (!this.need()) return;
    const i = (S.stopView ?? S.stops.length - 1) - 1;
    if (i < 0) return void vscode.window.setStatusBarMessage('pairup: this is the first stop', 3000);
    this.renderStop(i);
  }

  async switchMode(target?: 'tour' | 'implement', text?: string) {
    if (!this.need()) return;
    target = target || (S.mode === 'tour' ? 'implement' : 'tour');
    if (text === undefined) {
      text = await vscode.window.showInputBox({
        prompt: target === 'tour' ? 'Tour: what should the agent explain?' : 'Implement: what should the agent do? (empty = what the brief says)',
      });
      if (text === undefined) return;
    }
    S.mode = target;
    S.stopView = undefined;
    this.event('⇄', target + ' mode' + (text ? ': ' + text : ''), 'title');
    S.playing = true; S.started = true;
    this.deliver(P.switchMode(target, text), true);
    this.flushHeld();
    this.render();
  }

  skip() { if (!typer.skip()) vscode.window.setStatusBarMessage('pairup: nothing is being typed', 2000); }
  faster() { S.mult = Math.min(16, S.mult * 2); this.render(); }
  normalSpeed() { S.mult = 1; this.render(); }

  briefText(): string {
    const out = ['# ' + (S.title || 'pairup session ' + (S.session || '?')), '', `_${S.mode} · ${S.cwd}_`, '', S.brief.trim()];
    for (const u of S.updates) {
      out.push('', `## Update (${new Date((u.at || Date.now() / 1000) * 1000).toTimeString().slice(0, 5)})`, '', u.text.trim());
    }
    return out.join('\n');
  }

  async brief() {
    if (!this.need()) return;
    await vscode.commands.executeCommand('markdown.showPreviewToSide', vscode.Uri.parse('pairup-brief:/brief.md'));
  }

  async decisions() {
    const f = this.decisionsFile();
    if (!fs.existsSync(f)) fs.writeFileSync(f, '');
    await vscode.window.showTextDocument(vscode.Uri.file(f), { viewColumn: vscode.ViewColumn.Beside });
  }

  endSession() {
    if (!S.session || S.ended) return void vscode.window.showInformationMessage('pairup: no running session');
    S.ended = true;
    this.attention.stopWatch();
    S.chatting = false;
    if (typer.current) typer.abort('interrupted', P.ended);
    if (S.chatWaiter) { const w = S.chatWaiter; S.chatWaiter = undefined; w(P.ended, true); }
    S.showWaiter = undefined;
    this.flushHeld();
    this.server.set({ session: null });
    try { fs.unlinkSync(this.server.sessionPath(S.session)); } catch { /* gone */ }
    try { fs.unlinkSync(this.viewPath(S.session)); } catch { /* none */ }
    this.memento?.update('pairup.session', undefined);
    this.event('■', 'session ended', 'title');
  }

  // the session's view, kept next to the session file so a reloaded window picks up where it was
  memento?: vscode.Memento;
  private saveTimer?: NodeJS.Timeout;

  viewPath(id: string) { return this.server.sessionPath(id).replace(/\.json$/, '.view.json'); }

  saveSoon() {
    if (this.saveTimer || !S.session || S.ended) return;
    this.saveTimer = setTimeout(() => {
      this.saveTimer = undefined;
      if (!S.session || S.ended) return;
      const v = {
        version: 1, mode: S.mode, started: S.started, plan: S.plan, trail: S.trail, touched: [...S.touched],
        stops: S.stops.map((st) => ({ path: st.path, s: st.s, e: st.e, title: st.title, text: st.text, node: st.node, review: st.review })),
        diagram: S.diagram ? S.diagram.spec : null,
        log: S.log.slice(-500), chat: S.chat.map((c) => ({ who: c.who, text: c.text })),
      };
      try {
        const p = this.viewPath(S.session);
        fs.writeFileSync(p + '.tmp', JSON.stringify(v));
        fs.renameSync(p + '.tmp', p);
      } catch (e) { this.log('saving the view: ' + e); }
    }, 300);
  }

  loadView(id: string): any {
    try { return JSON.parse(fs.readFileSync(this.viewPath(id), 'utf8')); } catch { return undefined; }
  }

  private restoreView(v: any) {
    if (v.mode === 'tour' || v.mode === 'implement') S.mode = v.mode;
    S.plan = Array.isArray(v.plan) ? v.plan : [];
    S.trail = Array.isArray(v.trail) ? v.trail : [];
    S.touched = new Map(Array.isArray(v.touched) ? v.touched : []);
    S.stops = Array.isArray(v.stops) ? v.stops : [];
    S.started = !!v.started || S.started;
    if (Array.isArray(v.log) && v.log.length) S.log = v.log;
    S.chat = Array.isArray(v.chat) ? v.chat : [];
    for (const c of S.chat) if (c.who !== 'system') markdown(c.text).then((h) => { (c as any).html = h; this.render(); });
    if (v.diagram) {
      const d = Dg.render(v.diagram);
      if (typeof d !== 'string') S.diagram = { spec: v.diagram, render: d };
    }
    S.resumed = true;
    this.event('↺', `restored the session view (${S.stops.length} stops, ${S.plan.length} plan items)`, 'title');
    if (S.stops.length) void this.renderStop(S.stops.length - 1);
  }

  /** After a window reload: take back the session this workspace had, if its editor is gone. */
  reattach() {
    const id = this.memento?.get<string>('pairup.session');
    if (!id || S.session) return;
    const s = this.server.readSession(id);
    if (!s) { this.memento?.update('pairup.session', undefined); return; }
    if (s.editor && s.editor !== this.server.sockPath && fs.existsSync(s.editor)) {
      // still open elsewhere, unless that editor died and left its socket behind
      const pid = Number((/editor-(\d+)\.sock$/.exec(s.editor) || [])[1]);
      let alive = !pid;
      if (pid) { try { process.kill(pid, 0); alive = true; } catch { alive = false; } }
      if (alive) return;
    }
    void this.claim(id);
  }

  // sessions --------------------------------------------------------------------
  attach(s: any): string | undefined {
    if (S.session === s.id && !S.ended) return undefined;
    if (S.session && !S.ended) return `this window already has pairup session ${S.session}; end it first (pairup: End the session)`;
    reset();
    S.wpm = this.config<number>('wpm') || 100;
    S.session = s.id; S.title = s.title || ''; S.brief = s.brief || '';
    S.updates = Array.isArray(s.updates) ? s.updates : [];
    S.mode = s.mode === 'tour' ? 'tour' : 'implement';
    S.cwd = s.project || vscode.workspace.workspaceFolders?.[0]?.uri.fsPath || process.cwd();
    this.decos.clear();
    for (const e of vscode.window.visibleTextEditors) { e.setDecorations(focusDeco, []); e.setDecorations(stopDeco, []); }
    tracker.onPause();
    this.attention.startWatch();
    this.server.set({ session: s.id });
    this.briefChanged.fire(vscode.Uri.parse('pairup-brief:/brief.md'));
    this.event('●', `session ${s.id}: ${S.mode === 'tour' ? 'tour' : 'implementation'}${S.title ? ' — ' + S.title : ''}\nin ${S.cwd}`, 'title');
    this.event('·', S.mode === 'tour'
      ? `${this.key('next', '')} next stop · ${this.key('prev', '')} previous · ${this.key('ask', '')} ask · ${this.key('brief', '')} brief`
      : `${this.key('toggle', '')} to start · ${this.key('ask', '')} to talk · ${this.key('brief', '')} brief`, 'tool');
    const saved = this.loadView(s.id);
    if (saved) this.restoreView(saved);
    this.memento?.update('pairup.session', s.id);
    this.revealPanel();
    let auto = this.config<boolean | null>('autostart');
    if (auto === null || auto === undefined) auto = S.mode === 'tour';
    if (auto) setTimeout(() => this.play(), 0);
    this.render();
    return undefined;
  }

  async claim(id?: string): Promise<void> {
    if (id) {
      const s = this.server.readSession(id);
      if (!s) return void vscode.window.showWarningMessage(`pairup: no session ${id} (see \`pairup list\`)`);
      const err = this.attach(s);
      if (err) return void vscode.window.showWarningMessage('pairup: ' + err);
      s.editor = this.server.sockPath;
      this.server.writeSession(s);
      return;
    }
    const open = this.server.openSessions();
    if (!open.length) return void vscode.window.showInformationMessage('pairup: no session is waiting for an editor; ask your agent to start one (pairup skill).');
    if (open.length === 1) return this.claim(open[0].id);
    const pick = await vscode.window.showQuickPick(open.map((s) => ({
      label: s.id, description: `${s.mode} ${s.title || ''}`, detail: s.project, id: s.id,
    })), { placeHolder: 'pairup session' });
    if (pick) await this.claim(pick.id);
  }

  private link(conn: Conn, sid: string) {
    if (sid !== S.session || conn.sessions.has(sid)) return;
    conn.sessions.add(sid);
    S.links++;
    if (S.disconnected) { S.disconnected = false; this.event('●', 'agent reconnected', 'title'); }
  }

  statusText(): string {
    const out = [`session ${S.session}, ${S.mode} mode${S.title ? ' — ' + S.title : ''}`, 'state: ' + this.statusLine()];
    if (S.plan.length) {
      out.push(S.mode === 'tour' ? 'outline:' : 'plan:');
      for (const it of S.plan) out.push(`  ${it.id}. [${it.status}] ${it.title}`);
    }
    if (S.mode === 'tour') out.push(`stops shown: ${S.stops.length}`);
    if (S.touched.size) out.push('files changed: ' + [...S.touched.keys()].sort().map((p) => this.relpath(p)).join(', '));
    out.push('recent activity:');
    for (const l of S.log.slice(-15)) out.push('  ' + l.icon + ' ' + l.text.split('\n')[0]);
    return out.join('\n');
  }

  private handlers() {
    const H = this.server.handlers;
    const notHere = (sid: string) => `session ${sid} is not in this editor`;
    H.ping = (_p, respond) => respond(this.server.info);
    H.attach = (p, respond, conn) => {
      const err = this.attach(p);
      if (err) return respond(null, err);
      this.link(conn, p.id);
      respond({ ok: true });
    };
    H.hello = (p, respond, conn) => {
      if (p.session !== S.session || S.ended) return respond(null, notHere(p.session));
      this.link(conn, p.session);
      respond({ ok: true });
    };
    H.call = (p, respond, conn) => {
      if (p.session !== S.session) return respond(null, notHere(p.session));
      this.link(conn, p.session);
      this.call(p.tool, p.args || {}, (text, isError) => { this.render(); respond({ text, isError: !!isError }); });
    };
    H.relay = (p, respond, conn) => {
      if (p.session !== S.session || S.ended) return respond(null, notHere(p.session));
      this.link(conn, p.session);
      S.updates.push({ at: Date.now() / 1000, text: p.message });
      this.briefChanged.fire(vscode.Uri.parse('pairup-brief:/brief.md'));
      this.event('↪', 'from the main conversation:\n' + p.message, 'decision');
      const msg = P.relayed(p.message);
      if (S.finished && S.chatWaiter) this.deliver(msg, true);
      else {
        S.inbox = S.inbox !== undefined ? S.inbox + '\n\n' + msg : msg;
        S.inboxRaw = true;
        if (S.held.length) this.flushHeld();
      }
      this.render();
      respond({ ok: true });
    };
    H.status = (p, respond) => {
      if (p.session !== S.session) return respond(null, notHere(p.session));
      respond({ text: this.statusText() });
    };
    this.server.onDisconnect = (conn) => {
      if (!S.session || !conn.sessions.has(S.session)) return;
      S.links--;
      if (S.links <= 0 && !S.ended) {
        S.disconnected = true;
        this.event('⚠', 'the agent disconnected (did its Claude Code / opencode exit?)', 'warn');
      }
    };
    if (process.env.PAIRUP_TEST === '1') {
      // test hook (tests/test_hub.py): drive the session like a user would
      H.test = (p, respond) => {
        const a = p.arg;
        switch (p.cmd) {
          case 'state': return respond({
            session: S.session ?? null, mode: S.mode, status: this.statusLine(), stops: S.stops.length,
            plan: S.plan.length, diagram: !!S.diagram,
            log: S.log.map((l) => l.icon + ' ' + l.text), editorSession: this.server.info.session ?? null,
            notifications: { count: this.attention.count, sent: this.attention.sent, focused: this.attention.focused },
            quiet: S.quiet,
            review: this.reviewState(),
            attachment: S.attachment ? { rel: S.attachment.rel, s: S.attachment.s, e: S.attachment.e } : null,
            notice: this.lastNotice ?? null,
          });
          case 'message': this.userMessage(a); break;
          case 'askSelection': {
            // select lines of a file and ask about them, like the editor command would
            if (!(S.session && !S.ended)) { this.need(); return respond({ ok: false, notice: this.lastNotice }); }
            return void this.openDoc(this.abspath(a.path)!).then(async (doc) => {
              const ed = await vscode.window.showTextDocument(doc, { viewColumn: vscode.ViewColumn.One, preview: false });
              ed.selection = new vscode.Selection(a.start - 1, 0, a.end - 1, doc.lineAt(a.end - 1).text.length);
              this.ask();
              if (a.text) this.userMessage(a.text);
              respond({ ok: true });
            });
          }
          case 'end': this.endSession(); break;
          case 'next': this.next(); break;
          case 'play': this.play(); break;
          case 'claim': this.claim(a); break;
          case 'pause': this.pause(); break;
          case 'continue': this.continue(); break;
          case 'wpm': S.wpm = Number(a); break;
          case 'focus': this.attention.focused = !!a; break;
          case 'userEdit': {
            // the user types a line into a file (unsaved)
            return void this.openDoc(this.abspath(a.path)!).then(async (doc) => {
              const we = new vscode.WorkspaceEdit();
              we.insert(doc.uri, new vscode.Position(a.line, 0), a.text + '\n');
              await vscode.workspace.applyEdit(we);
              respond({ ok: true });
            });
          }
          default: return respond(null, 'unknown test command ' + p.cmd);
        }
        respond({ ok: true });
      };
    }
  }

  // tools -----------------------------------------------------------------------
  private typeInto(p: string, doc: vscode.TextDocument, ops: Op[], reply: Reply, verb: string) {
    if (!ops.length) return reply('No change: the new text is identical to the old.');
    const key = [p, ...ops.map((o) => `${o.off}:${o.del}\0${o.ins}`)].join('\x01');
    const fast = this.interrupted && this.interrupted.key === key ? this.interrupted.typed : 0;
    this.interrupted = undefined;
    let added = 0, removed = 0;
    for (const o of ops) { added += (o.ins.match(/\n/g) || []).length; removed += (o.del.match(/\n/g) || []).length; }
    const rel = this.relpath(p);
    const firstLine = doc.positionAt(ops[0].off).line + 1;
    typer.start(doc, ops, {
      fast,
      onDone: async (res) => {
        tracker.baseline(doc);
        if (res.ok) {
          if (!(await doc.save()) && doc.isDirty) return reply('Typed, but saving failed.', true);
          tracker.baseline(doc);
          S.touched.set(p, 'edit');
          S.trail.push({ path: p, kind: 'edit', line: firstLine });
          const off = !this.inPlan(rel);
          this.event('✎', `${verb} ${rel}  +${added} −${removed}${off ? '  ⚠ off-plan' : ''}`, off ? 'warn' : 'edit');
          let msg = `${verb === 'created' ? 'Created' : 'Edited'} ${rel} (typed and saved).`;
          if (off) msg += ' Note: this file is not in the plan; if that is intended, append it to the plan with a one-line reason.';
          reply(msg);
        } else if (res.reason === 'interrupted') {
          this.interrupted = { key, typed: res.typed };
          this.event('⏹', `edit of ${rel} interrupted, rolled back`, 'warn');
          reply(P.editInterrupted(res.message || '', res.typed, res.total));
        } else if (res.reason === 'user_modified') {
          this.event('⚠', `you modified ${rel} mid-edit; edit stopped (unsaved)`, 'warn');
          reply(`The user modified ${rel} while you were typing, so your edit stopped partway (${res.typed} of ${res.total} `
            + `characters) and was NOT saved. The buffer is now partially edited. Re-read the file with ${P.tool('read')} before continuing.`, true);
        } else {
          reply(`Edit failed (${res.reason}${res.message ? ': ' + res.message : ''}). Re-read the file and try again.`, true);
        }
      },
    });
  }

  tools = {
    plan(this: Pairup, a: any, reply: Reply) {
      const items = (a.items || []).map((it: any, i: number) => ({
        id: String(it.id ?? i + 1), title: it.title || '?', files: it.files || [], status: 'pending',
      }));
      if (a.mode === 'append') {
        const n = S.plan.length;
        items.forEach((it: any, i: number) => { if (a.items[i].id === undefined) it.id = String(n + i + 1); S.plan.push(it); });
      } else S.plan = items;
      this.event('☰', `plan ${a.mode === 'append' ? 'extended' : 'set'}: ${items.length} items`, 'title');
      reply(["Plan is on the user's screen:", ...S.plan.map((it) => `${it.id}. [${it.status}] ${it.title}`)].join('\n'));
    },

    check(this: Pairup, a: any, reply: Reply) {
      const it = S.plan.find((x) => x.id === String(a.id));
      if (!it) return reply('No plan item with id ' + a.id, true);
      it.status = a.status;
      this.event(a.status === 'done' ? '✔' : a.status === 'active' ? '▶' : '·', it.title + (a.note ? '  — ' + a.note : ''), a.status === 'active' ? 'active' : 'tool');
      reply(`Item ${a.id} is now ${a.status}.`);
    },

    async read(this: Pairup, a: any, reply: Reply) {
      const p = this.abspath(a.path);
      if (!p) return reply('path is required', true);
      if (fs.existsSync(p) && fs.statSync(p).isDirectory()) return reply(p + ' is a directory; list it with the shell (ls).', true);
      if (!fs.existsSync(p)) return reply('File does not exist: ' + p, true);
      const doc = await this.openDoc(p);
      const text = doc.getText();
      const lines = text.split(/\r?\n/);
      if (text.endsWith('\n')) lines.pop();
      const offset = Math.max(1, Number(a.offset) || 1), limit = Number(a.limit) || 2000;
      const last = Math.min(lines.length, offset + limit - 1);
      const out: string[] = [];
      for (let i = offset; i <= last; i++) {
        let l = lines[i - 1];
        if (l.length > 2000) l = l.slice(0, 2000) + '… [truncated]';
        out.push(String(i).padStart(6) + '\t' + l);
      }
      const fs0 = Number(a.focus_start) || undefined, fe = Number(a.focus_end) || fs0;
      const ed = await this.showDoc(doc, vscode.ViewColumn.Two);
      if (fs0) {
        const r = new vscode.Range(Math.max(0, fs0 - 1), 0, Math.max(0, (fe || fs0) - 1), 0);
        this.setDeco(focusDeco, doc, [r]);
        ed.revealRange(r, vscode.TextEditorRevealType.InCenterIfOutsideViewport);
      } else this.setDeco(focusDeco, undefined, []);
      S.trail.push({ path: p, kind: 'read', line: fs0 || offset });
      this.event('📖', this.relpath(p) + (fs0 ? `:${fs0}${fe && fe !== fs0 ? '-' + fe : ''}` : '') + (a.why ? '  — ' + a.why : ''), 'tool');
      if (!text) return reply('<file is empty>');
      let res = out.join('\n');
      if (last < lines.length) res += `\n… (${lines.length - last} more lines; use offset/limit)`;
      reply(res);
    },

    async edit(this: Pairup, a: any, reply: Reply) {
      const p = this.abspath(a.path);
      if (!p) return reply('path is required', true);
      if (!fs.existsSync(p)) return reply(`File does not exist: ${p}. Use write to create it.`, true);
      let oldS = String(a.old_string ?? ''), newS = String(a.new_string ?? '');
      if (!oldS) return reply('old_string must not be empty (use write for new files).', true);
      if (oldS === newS) return reply('old_string and new_string are identical.', true);
      const doc = await this.openDoc(p);
      await this.showDoc(doc, vscode.ViewColumn.One);
      if (doc.eol === vscode.EndOfLine.CRLF) { oldS = oldS.replace(/\r?\n/g, '\r\n'); newS = newS.replace(/\r?\n/g, '\r\n'); }
      const text = doc.getText();
      const occ: number[] = [];
      for (let i = text.indexOf(oldS); i >= 0; i = text.indexOf(oldS, i + oldS.length)) occ.push(i);
      if (!occ.length) {
        return reply(`old_string was not found in ${this.relpath(p)} (the editor buffer is the source of truth; `
          + 'the user may have changed it). Re-read the file and try again.', true);
      }
      if (occ.length > 1 && !a.replace_all) {
        return reply(`old_string matches ${occ.length} times in ${this.relpath(p)}; include more context to make it unique, or set replace_all.`, true);
      }
      const sub = diffOps(oldS, newS), ops: Op[] = [];
      for (const o of occ) for (const op of sub) ops.push({ off: o + op.off, del: op.del, ins: op.ins });
      this.typeInto(p, doc, ops, reply, 'edited');
    },

    async write(this: Pairup, a: any, reply: Reply) {
      const p = this.abspath(a.path);
      if (!p) return reply('path is required', true);
      let content = String(a.content ?? '');
      const existed = fs.existsSync(p);
      if (!existed) { fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, ''); }
      const doc = await this.openDoc(p);
      await this.showDoc(doc, vscode.ViewColumn.One);
      if (doc.eol === vscode.EndOfLine.CRLF) content = content.replace(/\r?\n/g, '\r\n');
      const ops = diffOps(doc.getText(), content);
      if (!ops.length && !existed) {
        S.touched.set(p, 'edit');
        this.render();
        return reply('Created empty file ' + this.relpath(p));
      }
      this.typeInto(p, doc, ops, reply, existed ? 'rewrote' : 'created');
    },

    log_decision(this: Pairup, a: any, reply: Reply) {
      const f = this.decisionsFile();
      fs.appendFileSync(f, `- **${a.decision || '?'}** — ${a.why || ''}${a.alternatives ? ` _(considered: ${a.alternatives})_` : ''}\n`);
      this.event('◆', 'decision: ' + (a.decision || '') + '\n' + (a.why || ''), 'decision');
      reply('Logged to ' + f);
    },

    diagram(this: Pairup, a: any, reply: Reply) {
      const d = Dg.render(a);
      if (typeof d === 'string') return reply('Diagram not drawn: ' + d, true);
      S.diagram = { spec: a, render: d };
      this.event('◇', `diagram: ${a.title || 'untitled'} (${(a.nodes || []).length} nodes)`, 'title');
      this.revealPanel();
      reply(`Diagram is on screen (${d.width}x${d.height}). Node ids for show(node=...): ${(a.nodes || []).map((n: any) => String(n.id)).join(', ')}`);
    },

    async show(this: Pairup, a: any, reply: Reply) {
      const p = this.abspath(a.path);
      if (!p) return reply('path is required', true);
      const rv: Review | undefined = a.review && typeof a.review === 'object' ? a.review : undefined;
      // a file deleted since the base: its old text is the document
      const deleted = rv?.status === 'deleted';
      if (!deleted && !fs.existsSync(p)) return reply('File does not exist: ' + p, true);
      const doc = deleted ? await vscode.workspace.openTextDocument(this.baseUri(p, rv!, 'old')) : await this.openDoc(p);
      const n = doc.lineCount - (doc.getText().endsWith('\n') ? 1 : 0);
      if ((Number(a.start_line) || 1) > n || (Number(a.end_line) || 0) > n + 1) {
        return reply(`${this.relpath(p)} has only ${n} lines, so lines ${a.start_line}-${a.end_line} do not exist. `
          + 'Re-read the file on its own and take the line numbers from that.', true);
      }
      const s = Math.max(1, Math.min(n, Number(a.start_line) || 1));
      const e = Math.max(s, Math.min(n, Number(a.end_line) || s));
      if (a.node !== undefined && S.diagram && !S.diagram.render.boxes[String(a.node)]) {
        return reply(`No diagram node with id "${a.node}" (ids: ${Object.keys(S.diagram.render.boxes).join(', ')}).`, true);
      }
      if (a.item !== undefined) {
        for (const it of S.plan) {
          if (it.id === String(a.item)) it.status = 'active';
          else if (it.status === 'active') it.status = 'done';
        }
      }
      const st: Stop = { path: p, s, e, title: a.title, text: a.explanation || '', node: a.node !== undefined ? String(a.node) : undefined, review: rv };
      if (S.resumed) {
        // the call that was waiting when the window went away, sent again: replace its restored copy
        S.resumed = false;
        const last = S.stops[S.stops.length - 1];
        if (last && last.path === st.path && last.s === st.s && last.e === st.e && last.node === st.node) S.stops.pop();
      }
      S.stops.push(st);
      S.trail.push({ path: p, kind: 'tour', line: s });
      this.event('📍', `${S.stops.length}. ${this.relpath(p)}:${s}-${e}${a.title ? '  — ' + a.title : ''}`, 'active');
      let finished = false;
      const finish = (text: string) => {
        if (finished) return;
        finished = true;
        S.showWaiter = undefined;
        if (S.chatWaiter === chat) S.chatWaiter = undefined;
        this.showFinish = undefined;
        this.render();
        reply(text);
      };
      const chat = (msg: string, raw?: boolean) => finish(raw ? msg : msg + '\n\n' + P.ASKED);
      S.showWaiter = () => finish(P.NEXT);
      S.chatWaiter = chat;
      this.showFinish = finish;
      await this.renderStop(S.stops.length - 1);
      this.attention.waiting('stop', `your turn: stop ${S.stops.length}${a.title ? ' — ' + a.title : ''}, press next when you have read it`);
    },

    say(this: Pairup, a: any, reply: Reply) {
      S.playing = false; S.chatting = true; S.answering = false;
      this.chatAppend('agent', a.message || '');
      this.event('💬', a.message || '', 'agent');
      S.chatWaiter = (msg) => reply(msg);
      this.revealPanel(true);
      this.render();
      this.attention.waiting('say', 'the agent is asking you: ' + String(a.message || '').trim().split('\n')[0]);
    },

    narrate(this: Pairup, a: any, reply: Reply) {
      const t = String(a.text || '').trim();
      if (t) {
        S.log.push({ icon: '', text: t, kind: 'narration' });
        if (S.chatting) this.chatAppend('agent', t);
        this.render();
      }
      reply('Shown to the user.');
    },

    done(this: Pairup, a: any, reply: Reply) {
      const summary = String(a.summary || '').trim();
      if (S.mode === 'tour') for (const it of S.plan) if (it.status === 'active') it.status = 'done';
      S.finished = true;
      this.event('✔', 'finished' + (summary ? ':\n' + summary : ''), 'title');
      if (summary) this.chatAppend('agent', summary);
      this.event('·', `ask a follow-up with ${this.key('ask', 'pairup: Pause and chat')}, switch modes with ${this.key('mode', 'pairup: Switch')}, or end the session with ${this.key('end', 'pairup: End')}`, 'tool');
      S.chatWaiter = (msg) => { S.finished = false; this.render(); reply(msg); };
      this.render();
      this.attention.waiting('done', 'the agent is done: ' + (summary.split('\n')[0] || 'ask a follow-up, or end the session'));
    },
  };

  // tour ------------------------------------------------------------------------
  async renderStop(i: number) {
    const st = S.stops[i];
    if (!st) return;
    const live = i === S.stops.length - 1;
    S.stopView = live ? undefined : i;
    const rv = st.review;
    const r = new vscode.Range(st.s - 1, 0, st.e - 1, 0);
    if (rv && rv.status !== 'unchanged') {
      // review: a diff editor, old version left, working tree right; the stop is marked on the side it refers to
      const old = this.baseUri(st.path, rv, 'old'), cur = rv.status === 'deleted' ? this.baseUri(st.path, rv, 'none') : vscode.Uri.file(st.path);
      const left = rv.status === 'added' ? this.baseUri(st.path, rv, 'none') : old;
      for (const u of [left, cur]) if (u.scheme === 'pairup-base') await vscode.workspace.openTextDocument(u);
      await vscode.commands.executeCommand('vscode.diff', left, cur,
        `${this.relpath(st.path)} (${rv.base} ↔ ${rv.status === 'deleted' ? 'deleted' : 'working tree'})`,
        { viewColumn: vscode.ViewColumn.One, preserveFocus: true, preview: false });
      const target = rv.status === 'deleted' ? old : cur;
      const doc = await vscode.workspace.openTextDocument(target);
      this.setDeco(stopDeco, doc, [r]);
      // the editors of a diff appear a moment after the command returns
      for (let k = 0; k < 40; k++) {
        const ed = vscode.window.visibleTextEditors.find((x) => x.document.uri.toString() === target.toString());
        if (ed) { ed.revealRange(r, vscode.TextEditorRevealType.AtTop); break; }
        await new Promise((res) => setTimeout(res, 50));
      }
    } else {
      const doc = await this.openDoc(st.path);
      const ed = await this.showDoc(doc, vscode.ViewColumn.One);
      this.setDeco(stopDeco, doc, [r]);
      ed.selection = new vscode.Selection(r.start, r.start);
      ed.revealRange(r, vscode.TextEditorRevealType.AtTop);
    }
    this.revealPanel();
    this.render();
  }

  /** The pairup-base: document for a review stop: the old version, or an empty side (added / deleted files). */
  baseUri(file: string, rv: Review, which: 'old' | 'none'): vscode.Uri {
    const rel = this.relpath(file).replace(/^\/+/, '');
    const uri = vscode.Uri.from({ scheme: 'pairup-base', path: `/${which === 'old' ? rv.base : '(none)'}/${rel}`, query: which === 'old' ? '' : 'none' });
    const key = uri.toString();
    if (which === 'old') {
      // the same ref and file give the same document; its text is the one sent with the latest stop
      this.baseDocs.set(key, rv.old);
      this.baseChanged.fire(uri);
    } else this.baseDocs.set(key, '');
    return uri;
  }

  baseChanged = new vscode.EventEmitter<vscode.Uri>();
  baseText(uri: vscode.Uri): string { return this.baseDocs.get(uri.toString()) ?? ''; }

  /** Click on a diagram box: revisit its stop, or ask the agent to show it. */
  selectNode(id: string) {
    if (!S.diagram) return;
    for (let i = S.stops.length - 1; i >= 0; i--) if (S.stops[i].node === id) return void this.renderStop(i);
    const label = (S.diagram.spec.nodes || []).find((n: any) => String(n.id) === id)?.label || id;
    this.deliver(`The user picked "${label}" (node ${id}) in the diagram and wants to look at it next. Show them that part (with show), then continue the tour.`, true);
  }
}

const mdCache = new Map<string, string>();
/** Markdown -> HTML with VS Code's own renderer. */
export async function markdown(text: string): Promise<string> {
  if (mdCache.has(text)) return mdCache.get(text)!;
  let html: string;
  try { html = await vscode.commands.executeCommand<string>('markdown.api.render', text); } catch {
    html = '<pre>' + text.replace(/[&<>]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' }[c]!)) + '</pre>';
  }
  mdCache.set(text, html);
  return html;
}
