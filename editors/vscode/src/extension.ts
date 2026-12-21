// pairup for VS Code: an agent in your own Claude Code / opencode works in this window
// while you watch. `pairup mcp` (started by that harness) connects to the socket here.
import * as vscode from 'vscode';
import { Pairup } from './core';
import { Panel } from './panel';
import { Server, socketDir } from './server';
import { S } from './state';

let server: Server | undefined;

export function activate(ctx: vscode.ExtensionContext) {
  const out = vscode.window.createOutputChannel('pairup');
  const cfg = vscode.workspace.getConfiguration('pairup');
  server = new Server(socketDir(cfg.get<string>('socketDir') || undefined), (m) => out.appendLine(m));
  const cwd = vscode.workspace.workspaceFolders?.[0]?.uri.fsPath || process.env.HOME || '/';
  let sock: string | undefined;
  try {
    sock = server.start(cwd);
    out.appendLine('listening on ' + sock);
  } catch (e) {
    vscode.window.showErrorMessage('pairup: ' + e);
  }
  // an agent started in this window's terminals pairs with this window
  if (sock) ctx.environmentVariableCollection.replace('PAIRUP_EDITOR', sock);
  ctx.environmentVariableCollection.description = 'pairup: lets an agent started here find this window';
  vscode.workspace.onDidChangeWorkspaceFolders(() => {
    server?.set({ cwd: vscode.workspace.workspaceFolders?.[0]?.uri.fsPath || cwd });
  });

  const p = new Pairup(server, out);
  p.memento = ctx.workspaceState;
  const panel = new Panel(p);
  const status = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 50);
  status.command = 'pairup.panel.focus';
  p.render = () => {
    panel.update();
    p.saveSoon();
    if (S.session) {
      status.text = '$(pair-programming) ' + p.statusLine().split('  ')[0];
      // it is your turn (or the agent went quiet): make the item stand out
      const turn = !S.ended && (S.showWaiter || S.chatWaiter || S.finished || S.quiet);
      status.backgroundColor = turn ? new vscode.ThemeColor('statusBarItem.warningBackground') : undefined;
      status.show();
    } else status.hide();
  };
  p.revealPanel = (focusChat) => panel.reveal(focusChat);

  ctx.subscriptions.push(
    out, status,
    vscode.window.registerWebviewViewProvider('pairup.panel', panel, { webviewOptions: { retainContextWhenHidden: true } }),
    vscode.workspace.registerTextDocumentContentProvider('pairup-base', {
      onDidChange: p.baseChanged.event,
      provideTextDocumentContent: (uri) => p.baseText(uri),
    }),
    vscode.workspace.registerTextDocumentContentProvider('pairup-brief', {
      onDidChange: p.briefChanged.event,
      provideTextDocumentContent: () => p.briefText(),
    }),
  );
  const cmd = (id: string, f: (...a: any[]) => unknown) => ctx.subscriptions.push(vscode.commands.registerCommand(id, f));
  cmd('pairup.attach', (id?: string) => p.claim(typeof id === 'string' ? id : undefined));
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

export function deactivate() {
  server?.stop();
}
