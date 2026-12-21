// Getting the user's attention: tell them when it is their turn (a tour stop waits
// for next, the agent asked something, the agent is done) and when the agent has
// gone quiet (no tool call for a while, though it should be working).
// Counterpart of lua/pairup/attention.lua.
//
// An information message with buttons (always for asking, finishing and going
// quiet; for a tour stop once the user has been idle for `pairup.notifyAfter`
// seconds, or right away when the window is not in front) plus the status bar.
import * as vscode from 'vscode';
import { S } from './state';
import * as typer from './typer';

export type Kind = 'stop' | 'say' | 'done' | 'quiet';

export interface Hooks {
  next(): void;
  openChat(): void;
  end(): void;
  render(): void;
  event(icon: string, text: string, kind: string): void;
}

export function fmt(mins: number): string {
  return mins >= 1 ? `${Math.round(mins)}m` : `${Math.round(mins * 60)}s`;
}

export class Attention {
  count = 0;
  sent: { kind: Kind; text: string; buttons: string[] }[] = [];
  focused = vscode.window.state.focused;
  private pending?: { kind: Kind; text: string; timer: NodeJS.Timeout };
  private watch?: NodeJS.Timeout;
  private lastActivity = Date.now();
  private wait = 0; // which wait the buttons of a message belong to

  constructor(private hooks: Hooks) {
    vscode.window.onDidChangeWindowState((w) => {
      this.focused = w.focused;
      // they walked away while a stop was waiting: tell them now
      if (!w.focused && this.pending) this.fire(this.pending);
    });
  }

  private cfg() {
    const c = vscode.workspace.getConfiguration('pairup');
    const env = (k: string) => (process.env[k] !== undefined && process.env[k] !== '' ? Number(process.env[k]) : undefined);
    return {
      on: c.get<boolean>('notify') !== false,
      after: env('PAIRUP_NOTIFY_AFTER') ?? c.get<number>('notifyAfter') ?? 15,
      quiet: env('PAIRUP_QUIET_MINUTES') ?? c.get<number>('quietMinutes') ?? 10,
    };
  }

  private cancel() {
    if (this.pending) { clearTimeout(this.pending.timer); this.pending = undefined; }
  }

  private show(kind: Kind, text: string) {
    const buttons = kind === 'stop' ? ['Next', 'Ask'] : kind === 'quiet' ? ['Ask', 'End session'] : kind === 'done' ? ['Open chat', 'End session'] : ['Reply'];
    this.count++;
    this.sent.push({ kind, text, buttons });
    if (this.sent.length > 20) this.sent.shift();
    const mine = ++this.wait;
    const msg = 'pairup: ' + text;
    const shown = kind === 'quiet' ? vscode.window.showWarningMessage(msg, ...buttons) : vscode.window.showInformationMessage(msg, ...buttons);
    Promise.resolve(shown).then((pick) => {
      if (!pick) return;
      if (kind !== 'quiet' && mine !== this.wait) return void vscode.window.setStatusBarMessage('pairup: that was already dealt with', 3000);
      if (pick === 'Next') this.hooks.next();
      else if (pick === 'End session') this.hooks.end();
      else this.hooks.openChat(); // Ask / Open chat / Reply
    });
  }

  private fire(p: { kind: Kind; text: string }) {
    if (this.pending !== p) return;
    this.cancel();
    if (S.ended || !S.session) return;
    this.show(p.kind, p.text);
  }

  /** The session now waits for the user. */
  waiting(kind: Exclude<Kind, 'quiet'>, text: string) {
    this.cancel();
    const c = this.cfg();
    this.wait++;
    if (!c.on) return;
    const delay = kind === 'stop' && this.focused ? c.after : 0;
    const p = { kind, text, timer: undefined as unknown as NodeJS.Timeout };
    this.pending = p as any;
    if (delay <= 0) return this.fire(p);
    p.timer = setTimeout(() => this.fire(p), delay * 1000);
  }

  minutesQuiet(): number { return (Date.now() - this.lastActivity) / 60000; }

  /** Something happened (a call arrived or was answered, the user pressed play). */
  activity(answered = false) {
    this.lastActivity = Date.now();
    if (answered) this.cancel();
    if (S.quiet) { S.quiet = false; this.hooks.render(); }
  }

  private working(): boolean {
    return !!S.session && !S.ended && S.started && S.playing && !S.disconnected
      && !S.showWaiter && !S.chatWaiter && !S.waiting && S.held.length === 0 && !typer.current;
  }

  private check() {
    const limit = this.cfg().quiet;
    if (!limit || limit <= 0 || !this.working()) return;
    const mins = this.minutesQuiet();
    if (mins < limit) return;
    if (!S.quiet) {
      S.quiet = true;
      const text = `the agent has been quiet for ${fmt(mins)} — it may have stopped without calling done; ask it, or end the session`;
      this.hooks.event('⚠', text, 'warn');
      if (this.cfg().on) this.show('quiet', text);
    }
    this.hooks.render();
  }

  stopWatch() {
    if (this.watch) clearInterval(this.watch);
    this.watch = undefined;
    this.cancel();
  }

  /** A session was attached: begin counting from now. */
  startWatch() {
    this.stopWatch();
    this.count = 0; this.sent = [];
    this.lastActivity = Date.now();
    const limit = this.cfg().quiet;
    if (!limit || limit <= 0) return;
    const every = Math.max(200, Math.min(15000, limit * 60 * 1000 / 4));
    this.watch = setInterval(() => this.check(), every);
  }
}
