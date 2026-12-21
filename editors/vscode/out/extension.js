"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.activate = activate;
exports.deactivate = deactivate;
// pairup for VS Code: an agent in your own Claude Code / opencode works in this window
// while you watch. `pairup mcp` (started by that harness) connects to the socket here.
const vscode = require("vscode");
const core_1 = require("./core");
const panel_1 = require("./panel");
const server_1 = require("./server");
const state_1 = require("./state");
let server;
function activate(ctx) {
    const out = vscode.window.createOutputChannel('pairup');
    const cfg = vscode.workspace.getConfiguration('pairup');
    server = new server_1.Server((0, server_1.socketDir)(cfg.get('socketDir') || undefined), (m) => out.appendLine(m));
    const cwd = vscode.workspace.workspaceFolders?.[0]?.uri.fsPath || process.env.HOME || '/';
    let sock;
    try {
        sock = server.start(cwd);
        out.appendLine('listening on ' + sock);
    }
    catch (e) {
        vscode.window.showErrorMessage('pairup: ' + e);
    }
    // an agent started in this window's terminals pairs with this window
    if (sock)
        ctx.environmentVariableCollection.replace('PAIRUP_EDITOR', sock);
    ctx.environmentVariableCollection.description = 'pairup: lets an agent started here find this window';
    vscode.workspace.onDidChangeWorkspaceFolders(() => {
        server?.set({ cwd: vscode.workspace.workspaceFolders?.[0]?.uri.fsPath || cwd });
    });
    const p = new core_1.Pairup(server, out);
    p.memento = ctx.workspaceState;
    const panel = new panel_1.Panel(p);
    const status = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 50);
    status.command = 'pairup.panel.focus';
    p.render = () => {
        panel.update();
        p.saveSoon();
        if (state_1.S.session) {
            status.text = '$(pair-programming) ' + p.statusLine().split('  ')[0];
            // it is your turn (or the agent went quiet): make the item stand out
            const turn = !state_1.S.ended && (state_1.S.showWaiter || state_1.S.chatWaiter || state_1.S.finished || state_1.S.quiet);
            status.backgroundColor = turn ? new vscode.ThemeColor('statusBarItem.warningBackground') : undefined;
            status.show();
        }
        else
            status.hide();
    };
    p.revealPanel = (focusChat) => panel.reveal(focusChat);
    ctx.subscriptions.push(out, status, vscode.window.registerWebviewViewProvider('pairup.panel', panel, { webviewOptions: { retainContextWhenHidden: true } }), vscode.workspace.registerTextDocumentContentProvider('pairup-base', {
        onDidChange: p.baseChanged.event,
        provideTextDocumentContent: (uri) => p.baseText(uri),
    }), vscode.workspace.registerTextDocumentContentProvider('pairup-brief', {
        onDidChange: p.briefChanged.event,
        provideTextDocumentContent: () => p.briefText(),
    }));
    const cmd = (id, f) => ctx.subscriptions.push(vscode.commands.registerCommand(id, f));
    cmd('pairup.attach', (id) => p.claim(typeof id === 'string' ? id : undefined));
    cmd('pairup.toggle', () => p.toggle());
    cmd('pairup.ask', () => p.ask()); // from the editor: the selection comes along
    cmd('pairup.askSelection', () => p.ask());
    cmd('pairup.detach', () => p.detach());
    cmd('pairup.continue', () => p.continue());
    cmd('pairup.next', () => p.next());
    cmd('pairup.prev', () => p.prev());
    cmd('pairup.mode', () => p.switchMode());
    cmd('pairup.skip', () => p.skip());
    cmd('pairup.faster', () => p.faster());
    cmd('pairup.normalSpeed', () => p.normalSpeed());
    cmd('pairup.brief', () => p.brief());
    cmd('pairup.diagram', () => panel.openDiagram());
    cmd('pairup.decisions', () => p.decisions());
    cmd('pairup.end', () => p.endSession());
    // reloaded window (or remote reconnect): pick the session back up
    setTimeout(() => p.reattach(), 0);
}
function deactivate() {
    server?.stop();
}
