// The editor end of pairup (same protocol as lua/pairup/server.lua): a unix socket
// that `pairup mcp` connects to, plus a registry file so it can find this window.
// One JSON message per line: {id, method, params} -> {id, result} | {id, error}.
import * as fs from 'fs';
import * as net from 'net';
import * as os from 'os';
import * as path from 'path';

export type Respond = (result: unknown, err?: string) => void;
export interface Conn { sock: net.Socket; sessions: Set<string> }
export type Handler = (params: any, respond: Respond, conn: Conn) => void;

export function socketDir(setting?: string): string {
  if (setting) return setting.replace(/^~(?=\/|$)/, os.homedir());
  if (process.env.PAIRUP_SOCKET_DIR) return process.env.PAIRUP_SOCKET_DIR.replace(/^~(?=\/|$)/, os.homedir());
  if (process.env.XDG_RUNTIME_DIR) return path.join(process.env.XDG_RUNTIME_DIR, 'pairup');
  return '/tmp/pairup-' + (process.env.USER || String(os.userInfo().uid));
}

export class Server {
  handlers: Record<string, Handler> = {};
  onDisconnect: (c: Conn) => void = () => {};
  info: Record<string, unknown> = {};
  sockPath?: string;
  private infoPath?: string;
  private server?: net.Server;

  constructor(public dir: string, private log: (m: string) => void) {}

  start(cwd: string): string {
    fs.mkdirSync(this.dir, { recursive: true, mode: 0o700 });
    const pid = process.pid;
    const sock = path.join(this.dir, `editor-${pid}.sock`);
    if (Buffer.byteLength(sock) > 100) {
      throw new Error(`socket path too long (${Buffer.byteLength(sock)} bytes): ${sock}. `
        + 'Set the pairup.socketDir setting (or PAIRUP_SOCKET_DIR) to a shorter directory.');
    }
    try { fs.unlinkSync(sock); } catch { /* not there */ }
    this.server = net.createServer((s) => this.accept(s));
    this.server.listen(sock, () => { try { fs.chmodSync(sock, 0o600); } catch { /* ignore */ } });
    this.sockPath = sock;
    this.infoPath = path.join(this.dir, `editor-${pid}.json`);
    this.info = { kind: 'vscode', pid, socket: sock, cwd, tab: null, session: null };
    this.writeInfo();
    return sock;
  }

  set(t: Record<string, unknown>) {
    Object.assign(this.info, t);
    this.writeInfo();
  }

  private writeInfo() {
    if (!this.infoPath) return;
    try {
      fs.writeFileSync(this.infoPath + '.tmp', JSON.stringify(this.info));
      fs.renameSync(this.infoPath + '.tmp', this.infoPath);
    } catch (e) { this.log('registry: ' + e); }
  }

  private accept(sock: net.Socket) {
    const conn: Conn = { sock, sessions: new Set() };
    let partial = '';
    sock.setEncoding('utf8');
    sock.on('data', (chunk: string) => {
      partial += chunk;
      let nl: number;
      while ((nl = partial.indexOf('\n')) >= 0) {
        const line = partial.slice(0, nl);
        partial = partial.slice(nl + 1);
        if (line.trim()) this.onLine(conn, line);
      }
    });
    sock.on('close', () => this.onDisconnect(conn));
    sock.on('error', () => { /* closed underneath us */ });
  }

  private onLine(conn: Conn, line: string) {
    let msg: any;
    try { msg = JSON.parse(line); } catch { return this.log('bad json: ' + line.slice(0, 200)); }
    let answered = false;
    const respond: Respond = (result, err) => {
      if (answered || conn.sock.destroyed) return;
      answered = true;
      const out: any = { id: msg.id };
      if (err) out.error = { message: String(err) }; else out.result = result ?? null;
      conn.sock.write(JSON.stringify(out) + '\n');
    };
    const h = this.handlers[msg.method];
    if (!h) return respond(null, 'unknown method ' + msg.method);
    try { h(msg.params || {}, respond, conn); } catch (e) {
      this.log(`${msg.method}: ${e}`);
      respond(null, 'pairup (editor) error: ' + e);
    }
  }

  stop() {
    this.server?.close();
    for (const p of [this.sockPath, this.infoPath]) if (p) { try { fs.unlinkSync(p); } catch { /* gone */ } }
  }

  // session files (written by `pairup mcp start`, claimed here with "pairup: Attach")
  sessionPath(id: string) { return path.join(this.dir, `session-${id}.json`); }

  readSession(id: string): any {
    try { return JSON.parse(fs.readFileSync(this.sessionPath(id), 'utf8')); } catch { return null; }
  }

  writeSession(s: any) {
    const p = this.sessionPath(s.id);
    fs.writeFileSync(p + '.vscode.tmp', JSON.stringify(s));
    fs.renameSync(p + '.vscode.tmp', p);
  }

  /** Sessions waiting for an editor (or whose editor is gone). */
  openSessions(): any[] {
    let names: string[] = [];
    try { names = fs.readdirSync(this.dir); } catch { return []; }
    const out: any[] = [];
    for (const n of names) {
      const m = /^session-(\w+)\.json$/.exec(n);
      if (!m) continue;
      const s = this.readSession(m[1]);
      const ed = s && s.editor;
      const live = ed && ed !== this.sockPath && fs.existsSync(ed);
      if (s && !live) out.push(s);
    }
    return out.sort((a, b) => (b.created || 0) - (a.created || 0));
  }
}
