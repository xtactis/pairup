#!/usr/bin/env python3
"""pairup mcp <-> editor, without a model: python3 tests/test_hub.py

Starts headless neovims with the plugin and drives `pairup mcp` over stdio the
way a harness would: pairing, the sandbox-side path checks, live edits, relay,
say, done and the end of a session.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
fails = 0


def ok(cond, msg):
    global fails
    if not cond:
        fails += 1
        print("FAIL: " + msg)


tmp = tempfile.mkdtemp(prefix="pairup-hub-")
sockdir = os.path.join(tmp, "sock")
project = os.path.join(tmp, "proj")
os.makedirs(os.path.join(project, "src"))
subprocess.run(["git", "init", "-q", project], check=True)
with open(os.path.join(project, "src", "app.py"), "w") as f:
    f.write("def main():\n    return 1\n")
locked = os.path.join(project, "locked")
os.makedirs(locked)
os.chmod(locked, 0o500)

base_env = {k: v for k, v in os.environ.items() if k not in ("HERDR_TAB_ID", "TMUX_PANE", "TMUX")}
base_env["PAIRUP_SOCKET_DIR"] = sockdir
base_env["XDG_STATE_HOME"] = os.path.join(tmp, "state")

editors = []


def start_editor(name, cwd, tab=None):
    env = dict(base_env)
    if tab:
        env["HERDR_TAB_ID"] = tab
    rpc = os.path.join(tmp, name + ".rpc")
    lua = ("vim.opt.rtp:prepend('%s'); require('pairup').setup({ keys = {}, wpm = 60000, autostart = true })" % ROOT)
    p = subprocess.Popen(["nvim", "--headless", "-u", "NONE", "--listen", rpc, "-c", "lua " + lua],
                         cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    editors.append(p)
    for _ in range(100):
        if os.path.exists(os.path.join(sockdir, "editor-%d.json" % p.pid)):
            break
        time.sleep(0.05)
    return {"proc": p, "rpc": rpc}


def lua(ed, expr):
    r = subprocess.run(["nvim", "--server", ed["rpc"], "--remote-expr", 'luaeval("%s")' % expr.replace('"', '\\"')],
                       capture_output=True, text=True, timeout=10)
    return r.stdout.strip()


class Mcp:
    def __init__(self, env_extra=None, cwd=project):
        env = dict(base_env)
        env.update(env_extra or {})
        self.p = subprocess.Popen([sys.executable, os.path.join(ROOT, "bin", "pairup"), "mcp"], cwd=cwd, env=env,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
        self.n = 0
        self.lock = threading.Lock()
        self.results = {}
        self.events = {}
        threading.Thread(target=self._read, daemon=True).start()
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t"}})

    def _read(self):
        for line in self.p.stdout:
            msg = json.loads(line)
            self.results[msg["id"]] = msg
            self.events[msg["id"]].set()

    def send(self, method, params):
        with self.lock:
            self.n += 1
            rid = self.n
            self.events[rid] = threading.Event()
            self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}) + "\n")
            self.p.stdin.flush()
        return rid

    def wait(self, rid, timeout=20):
        if not self.events[rid].wait(timeout):
            return None
        return self.results[rid]

    def rpc(self, method, params, timeout=20):
        return self.wait(self.send(method, params), timeout)

    def call_async(self, name, args):
        return self.send("tools/call", {"name": name, "arguments": args})

    def text(self, rid, timeout=20):
        r = self.wait(rid, timeout)
        if r is None:
            return None, None
        res = r["result"]
        return res["content"][0]["text"], res.get("isError")

    def call(self, name, args, timeout=20):
        return self.text(self.call_async(name, args), timeout)

    def close(self):
        self.p.stdin.close()
        self.p.wait(5)


def read(p):
    with open(p) as f:
        return f.read()


try:
    A = start_editor("a", project)
    m = Mcp()

    tools = m.rpc("tools/list", {})["result"]["tools"]
    names = {t["name"] for t in tools}
    ok({"start", "relay", "status", "doctor", "brief", "narrate", "plan", "read", "edit", "write", "show", "say", "done"} <= names,
       "tools listed: %s" % sorted(names))
    plan_def = next(t for t in tools if t["name"] == "plan")
    ok("session" in plan_def["inputSchema"]["required"], "editor tools require a session")

    doc, _ = m.call("doctor", {})
    ok("writable: yes" in doc and "free" in doc, "doctor sees the editor: " + doc)

    # one free editor on this project: it attaches
    txt, err = m.call("start", {"brief": "Add a greeting.\n\nKeep it small.", "mode": "implement", "title": "greet"})
    ok(not err and "open in the user's nvim" in txt, "start attaches the only editor: " + txt)
    sid = txt.split("`")[1]
    ok(lua(A, "require('pairup.state').session") == sid, "editor has the session")

    txt, err = m.call("brief", {"session": sid})
    ok("Keep it small." in txt and "MODE: implement" in txt, "brief: " + txt)

    txt, err = m.call("plan", {"session": sid, "items": [{"title": "greet", "files": ["src/app.py", "src/greet.py"]}]})
    ok(not err and "greet" in txt, "plan: %s" % txt)
    m.call("narrate", {"session": sid, "text": "I'll add a greet helper first, then call it from main."})
    log = lua(A, "table.concat(vim.api.nvim_buf_get_lines(require('pairup.ui').log_buf(), 0, -1, false), ' | ')")
    ok("greet helper" in log, "narration in the activity panel: " + log)

    txt, err = m.call("write", {"session": sid, "path": "src/greet.py", "content": "def greet(name):\n    return 'hi ' + name\n"})
    ok(not err and read(os.path.join(project, "src/greet.py")) == "def greet(name):\n    return 'hi ' + name\n", "write: %s" % txt)
    txt, err = m.call("edit", {"session": sid, "path": "src/app.py", "old_string": "return 1", "new_string": "return 2"})
    ok(not err and "return 2" in read(os.path.join(project, "src/app.py")), "edit: %s" % txt)
    txt, err = m.call("read", {"session": sid, "path": "src/app.py", "focus_start": 1, "focus_end": 2, "why": "check"})
    ok(not err and "return 2" in txt, "read: %s" % txt)

    # checked from the mcp process before the editor touches anything
    txt, err = m.call("read", {"session": sid, "path": "/etc/shadow"})
    ok(err and "may not read" in txt, "unreadable file refused: %s" % txt)
    txt, err = m.call("write", {"session": sid, "path": "locked/x.py", "content": "x"})
    ok(err and "No write access" in txt and not os.path.exists(os.path.join(locked, "x.py")), "unwritable dir refused: %s" % txt)
    txt, err = m.call("plan", {"session": "zzzz", "items": []})
    ok(err and "unknown pairup session" in txt, "unknown session refused")

    # relay from the main conversation reaches the subagent at its next step
    txt, err = m.call("relay", {"session": sid, "message": "Call it salute instead."})
    ok(not err and "Relayed" in txt, "relay: " + txt)
    txt, err = m.call("check", {"session": sid, "id": "1", "status": "active"})
    ok("Call it salute instead." in txt and "NOT executed" in txt, "relayed message delivered: %s" % txt)
    txt, _ = m.call("brief", {"session": sid})
    ok("salute" in txt and "Update from the main conversation" in txt, "relay saved in the brief")
    txt, _ = m.call("status", {"session": sid})
    ok("plan:" in txt and "greet" in txt and "src/greet.py" in txt, "status: " + txt)

    # say waits for the user's reply in the editor
    rid = m.call_async("say", {"session": sid, "message": "salute or greet?"})
    time.sleep(0.5)
    ok(m.wait(rid, 0.1) is None, "say waits")
    lua(A, "require('pairup').user_message('salute')")
    txt, _ = m.text(rid)
    ok(txt and "salute" in txt, "say returns the reply: %s" % txt)

    # done waits; ending the session releases it
    rid = m.call_async("done", {"session": sid, "summary": "Added greet."})
    time.sleep(0.5)
    ok(m.wait(rid, 0.1) is None, "done waits")
    lua(A, "require('pairup').end_session()")
    txt, _ = m.text(rid)
    ok(txt and "ended this pairup session" in txt, "end releases done: %s" % txt)
    ok(not os.path.exists(os.path.join(sockdir, "session-%s.json" % sid)), "session file removed")
    ok(lua(A, "tostring(require('pairup.server').info().session == vim.NIL)") == "true", "editor free again")

    # two free editors and no terminal tab to go by: the user picks with :Pairup <id>
    B = start_editor("b", project)
    txt, err = m.call("start", {"brief": "Explain main.", "mode": "tour"})
    sid2 = txt.split("`")[1]
    ok("No editor attached yet" in txt and ":Pairup %s" % sid2 in txt, "ambiguous: asks the user: " + txt)
    rid = m.call_async("plan", {"session": sid2, "items": [{"title": "main", "files": ["src/app.py"]}]})
    time.sleep(1.5)
    ok(m.wait(rid, 0.1) is None, "the subagent waits for an editor")
    lua(B, "require('pairup').claim('%s')" % sid2)
    txt, err = m.text(rid, 10)
    ok(txt and not err and "main" in txt, "claimed editor serves the session: %s" % txt)
    ok(lua(B, "require('pairup.state').session") == sid2, "B has the session")
    lua(B, "require('pairup').end_session()")

    # same terminal tab wins, even with other free editors around
    C = start_editor("c", tmp, tab="w9:tT")
    m2 = Mcp({"HERDR_TAB_ID": "w9:tT"})
    txt, err = m2.call("start", {"brief": "x", "mode": "tour"})
    ok("this terminal tab" in txt, "same-tab editor chosen: " + txt)
    sid3 = txt.split("`")[1]
    ok(lua(C, "require('pairup.state').session") == sid3, "C has the session")
    # a session started from a tab with no free editor doesn't grab one elsewhere
    m3 = Mcp({"HERDR_TAB_ID": "w9:other"})
    txt, err = m3.call("start", {"brief": "y", "mode": "tour"})
    ok("No editor attached yet" in txt, "no editor in this tab, two tab-less candidates: ask: " + txt)

    # the editor going away is noticed; a new one can take the session over
    m2.close()
    time.sleep(0.5)
    ok("DISCONNECTED" in lua(C, "require('pairup.ui').status_line()"), "editor notices the agent went away")
    for x in (m, m3):
        x.close()
finally:
    for p in editors:
        p.terminate()
    os.chmod(locked, 0o700)
    shutil.rmtree(tmp, ignore_errors=True)

print("hub ok" if fails == 0 else "hub FAILED: %d" % fails)
sys.exit(1 if fails else 0)
