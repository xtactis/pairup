"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Attention = void 0;
exports.fmt = fmt;
// Getting the user's attention: tell them when it is their turn (a tour stop waits
// for next, the agent asked something, the agent is done) and when the agent has
// gone quiet (no tool call for a while, though it should be working).
// Counterpart of lua/pairup/attention.lua.
//
// An information message with buttons (always for asking, finishing and going
// quiet; for a tour stop once the user has been idle for `pairup.notifyAfter`
// seconds, or right away when the window is not in front) plus the status bar.
const vscode = require("vscode");
const state_1 = require("./state");
const typer = require("./typer");
function fmt(mins) {
    return mins >= 1 ? `${Math.round(mins)}m` : `${Math.round(mins * 60)}s`;
}
class Attention {
    hooks;
    count = 0;
    sent = [];
    focused = vscode.window.state.focused;
    pending;
    watch;
    lastActivity = Date.now();
    wait = 0; // which wait the buttons of a message belong to
    constructor(hooks) {
        this.hooks = hooks;
        vscode.window.onDidChangeWindowState((w) => {
            this.focused = w.focused;
            // they walked away while a stop was waiting: tell them now
            if (!w.focused && this.pending)
                this.fire(this.pending);
        });
    }
    cfg() {
        const c = vscode.workspace.getConfiguration('pairup');
        const env = (k) => (process.env[k] !== undefined && process.env[k] !== '' ? Number(process.env[k]) : undefined);
        return {
            on: c.get('notify') !== false,
            after: env('PAIRUP_NOTIFY_AFTER') ?? c.get('notifyAfter') ?? 15,
            quiet: env('PAIRUP_QUIET_MINUTES') ?? c.get('quietMinutes') ?? 10,
        };
    }
    cancel() {
        if (this.pending) {
            clearTimeout(this.pending.timer);
            this.pending = undefined;
        }
    }
    show(kind, text) {
        const buttons = kind === 'stop' ? ['Next', 'Ask'] : kind === 'quiet' ? ['Ask', 'End session'] : kind === 'done' ? ['Open chat', 'End session'] : ['Reply'];
        this.count++;
        this.sent.push({ kind, text, buttons });
        if (this.sent.length > 20)
            this.sent.shift();
        const mine = ++this.wait;
        const msg = 'pairup: ' + text;
        const shown = kind === 'quiet' ? vscode.window.showWarningMessage(msg, ...buttons) : vscode.window.showInformationMessage(msg, ...buttons);
        Promise.resolve(shown).then((pick) => {
            if (!pick)
                return;
            if (kind !== 'quiet' && mine !== this.wait)
                return void vscode.window.setStatusBarMessage('pairup: that was already dealt with', 3000);
            if (pick === 'Next')
                this.hooks.next();
            else if (pick === 'End session')
                this.hooks.end();
            else
                this.hooks.openChat(); // Ask / Open chat / Reply
        });
    }
    fire(p) {
        if (this.pending !== p)
            return;
        this.cancel();
        if (state_1.S.ended || !state_1.S.session)
            return;
        this.show(p.kind, p.text);
    }
    /** The session now waits for the user. */
    waiting(kind, text) {
        this.cancel();
        const c = this.cfg();
        this.wait++;
        if (!c.on)
            return;
        const delay = kind === 'stop' && this.focused ? c.after : 0;
        const p = { kind, text, timer: undefined };
        this.pending = p;
        if (delay <= 0)
            return this.fire(p);
        p.timer = setTimeout(() => this.fire(p), delay * 1000);
    }
    minutesQuiet() { return (Date.now() - this.lastActivity) / 60000; }
    /** Something happened (a call arrived or was answered, the user pressed play). */
    activity(answered = false) {
        this.lastActivity = Date.now();
        if (answered)
            this.cancel();
        if (state_1.S.quiet) {
            state_1.S.quiet = false;
            this.hooks.render();
        }
    }
    working() {
        return !!state_1.S.session && !state_1.S.ended && state_1.S.started && state_1.S.playing && !state_1.S.disconnected
            && !state_1.S.showWaiter && !state_1.S.chatWaiter && !state_1.S.waiting && state_1.S.held.length === 0 && !typer.current;
    }
    check() {
        const limit = this.cfg().quiet;
        if (!limit || limit <= 0 || !this.working())
            return;
        const mins = this.minutesQuiet();
        if (mins < limit)
            return;
        if (!state_1.S.quiet) {
            state_1.S.quiet = true;
            const text = `the agent has been quiet for ${fmt(mins)} — it may have stopped without calling done; ask it, or end the session`;
            this.hooks.event('⚠', text, 'warn');
            if (this.cfg().on)
                this.show('quiet', text);
        }
        this.hooks.render();
    }
    stopWatch() {
        if (this.watch)
            clearInterval(this.watch);
        this.watch = undefined;
        this.cancel();
    }
    /** A session was attached: begin counting from now. */
    startWatch() {
        this.stopWatch();
        this.count = 0;
        this.sent = [];
        this.lastActivity = Date.now();
        const limit = this.cfg().quiet;
        if (!limit || limit <= 0)
            return;
        const every = Math.max(200, Math.min(15000, limit * 60 * 1000 / 4));
        this.watch = setInterval(() => this.check(), every);
    }
}
exports.Attention = Attention;
