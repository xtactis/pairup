"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Server = void 0;
exports.socketDir = socketDir;
// The editor end of pairup (same protocol as lua/pairup/server.lua): a unix socket
// that `pairup mcp` connects to, plus a registry file so it can find this window.
// One JSON message per line: {id, method, params} -> {id, result} | {id, error}.
const fs = require("fs");
const net = require("net");
const os = require("os");
const path = require("path");
function socketDir(setting) {
    if (setting)
        return setting.replace(/^~(?=\/|$)/, os.homedir());
    if (process.env.PAIRUP_SOCKET_DIR)
        return process.env.PAIRUP_SOCKET_DIR.replace(/^~(?=\/|$)/, os.homedir());
    if (process.env.XDG_RUNTIME_DIR)
        return path.join(process.env.XDG_RUNTIME_DIR, 'pairup');
    return '/tmp/pairup-' + (process.env.USER || String(os.userInfo().uid));
}
class Server {
    dir;
    log;
    handlers = {};
    onDisconnect = () => { };
    info = {};
    sockPath;
    infoPath;
    server;
    constructor(dir, log) {
        this.dir = dir;
        this.log = log;
    }
    start(cwd) {
        fs.mkdirSync(this.dir, { recursive: true, mode: 0o700 });
        const pid = process.pid;
        const sock = path.join(this.dir, `editor-${pid}.sock`);
        if (Buffer.byteLength(sock) > 100) {
            throw new Error(`socket path too long (${Buffer.byteLength(sock)} bytes): ${sock}. `
                + 'Set the pairup.socketDir setting (or PAIRUP_SOCKET_DIR) to a shorter directory.');
        }
        try {
            fs.unlinkSync(sock);
        }
        catch { /* not there */ }
        this.server = net.createServer((s) => this.accept(s));
        this.server.listen(sock, () => { try {
            fs.chmodSync(sock, 0o600);
        }
        catch { /* ignore */ } });
        this.sockPath = sock;
        this.infoPath = path.join(this.dir, `editor-${pid}.json`);
        this.info = { kind: 'vscode', pid, socket: sock, cwd, tab: null, session: null };
        this.writeInfo();
        return sock;
    }
    set(t) {
        Object.assign(this.info, t);
        this.writeInfo();
    }
    writeInfo() {
        if (!this.infoPath)
            return;
        try {
            fs.writeFileSync(this.infoPath + '.tmp', JSON.stringify(this.info));
            fs.renameSync(this.infoPath + '.tmp', this.infoPath);
        }
        catch (e) {
            this.log('registry: ' + e);
        }
    }
    accept(sock) {
        const conn = { sock, sessions: new Set() };
        let partial = '';
        sock.setEncoding('utf8');
        sock.on('data', (chunk) => {
            partial += chunk;
            let nl;
            while ((nl = partial.indexOf('\n')) >= 0) {
                const line = partial.slice(0, nl);
                partial = partial.slice(nl + 1);
                if (line.trim())
                    this.onLine(conn, line);
            }
        });
        sock.on('close', () => this.onDisconnect(conn));
        sock.on('error', () => { });
    }
    onLine(conn, line) {
        let msg;
        try {
            msg = JSON.parse(line);
        }
        catch {
            return this.log('bad json: ' + line.slice(0, 200));
        }
        let answered = false;
        const respond = (result, err) => {
            if (answered || conn.sock.destroyed)
                return;
            answered = true;
            const out = { id: msg.id };
            if (err)
                out.error = { message: String(err) };
            else
                out.result = result ?? null;
            conn.sock.write(JSON.stringify(out) + '\n');
        };
        const h = this.handlers[msg.method];
        if (!h)
            return respond(null, 'unknown method ' + msg.method);
        try {
            h(msg.params || {}, respond, conn);
        }
        catch (e) {
            this.log(`${msg.method}: ${e}`);
            respond(null, 'pairup (editor) error: ' + e);
        }
    }
    stop() {
        this.server?.close();
        for (const p of [this.sockPath, this.infoPath])
            if (p) {
                try {
                    fs.unlinkSync(p);
                }
                catch { /* gone */ }
            }
    }
    // session files (written by `pairup mcp start`, claimed here with "pairup: Attach")
    sessionPath(id) { return path.join(this.dir, `session-${id}.json`); }
    readSession(id) {
        try {
            return JSON.parse(fs.readFileSync(this.sessionPath(id), 'utf8'));
        }
        catch {
            return null;
        }
    }
    writeSession(s) {
        const p = this.sessionPath(s.id);
        fs.writeFileSync(p + '.vscode.tmp', JSON.stringify(s));
        fs.renameSync(p + '.vscode.tmp', p);
    }
    /** Sessions waiting for an editor (or whose editor is gone). */
    openSessions() {
        let names = [];
        try {
            names = fs.readdirSync(this.dir);
        }
        catch {
            return [];
        }
        const out = [];
        for (const n of names) {
            const m = /^session-(\w+)\.json$/.exec(n);
            if (!m)
                continue;
            const s = this.readSession(m[1]);
            const ed = s && s.editor;
            const live = ed && ed !== this.sockPath && fs.existsSync(ed);
            if (s && !live)
                out.push(s);
        }
        return out.sort((a, b) => (b.created || 0) - (a.created || 0));
    }
}
exports.Server = Server;
