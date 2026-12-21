#!/usr/bin/env python3
"""pairup mcp <-> editors, without a model:

    python3 tests/test_hub.py               # headless neovims
    EDITOR=vscode python3 tests/test_hub.py # headless VS Code windows (editors/vscode)

Starts editors with the plugin/extension and drives `pairup mcp` over stdio the
way a harness would: pairing, the sandbox-side path checks, live edits, relay,
say, done and the end of a session. The editors are driven through their test
hook (PAIRUP_TEST=1), so the same checks run against both.
"""
import glob
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EDITOR = os.environ.get("EDITOR_UNDER_TEST") or ("vscode" if os.environ.get("EDITOR") == "vscode" else "nvim")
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

base_env = {k: v for k, v in os.environ.items() if k not in ("HERDR_TAB_ID", "TMUX_PANE", "TMUX", "PAIRUP_EDITOR")}
base_env["PAIRUP_SOCKET_DIR"] = sockdir
base_env["XDG_STATE_HOME"] = os.path.join(tmp, "state")
base_env["PAIRUP_TEST"] = "1"

procs = []


def new_editor_info(before, timeout=60):
    deadline = time.time() + timeout
    while time.time() < deadline:
        now = set(glob.glob(os.path.join(sockdir, "editor-*.json"))) - before
        for f in now:
            try:
                with open(f) as fh:
                    info = json.load(fh)
                if os.path.exists(info["socket"]):
                    return info
            except (OSError, ValueError):
                pass
        time.sleep(0.1)
    raise SystemExit("editor did not register")


def start_editor(name, cwd, kind=EDITOR, tab=None, env_extra=None, again=False):
    env = dict(base_env)
    env.update(env_extra or {})
    if tab:
        env["HERDR_TAB_ID"] = tab
    os.makedirs(sockdir, exist_ok=True)
    before = set(glob.glob(os.path.join(sockdir, "editor-*.json")))
    if kind == "nvim":
        lua = "vim.opt.rtp:prepend('%s'); require('pairup').setup({ keys = {}, wpm = 60000, autostart = true })" % ROOT
        cmd = ["nvim", "--headless", "-u", "NONE", "-c", "lua " + lua]
    else:
        ud = os.path.join(tmp, "vscode-" + name)
        os.makedirs(os.path.join(ud, "User"), exist_ok=again)
        with open(os.path.join(ud, "User", "settings.json"), "w") as f:
            json.dump({"security.workspace.trust.enabled": False, "workbench.startupEditor": "none",
                       "pairup.wpm": 60000, "pairup.autostart": True, "git.enabled": False}, f)
        cmd = ["code", "--ozone-platform=headless", "--user-data-dir", ud, "--extensions-dir", os.path.join(ud, "ext"),
               "--extensionDevelopmentPath=" + os.path.join(ROOT, "editors", "vscode"), "--disable-extensions",
               "--new-window", "--wait", cwd]
    p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
    procs.append(p)
    info = new_editor_info(before)
    info["name"] = name
    return info


def ctl(ed, cmd, arg=None):
    """Drive an editor through its test hook."""
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(10)
    s.connect(ed["socket"])
    s.sendall((json.dumps({"id": 1, "method": "test", "params": {"cmd": cmd, "arg": arg}}) + "\n").encode())
    line = s.makefile("rb").readline()
    s.close()
    msg = json.loads(line)
    if "error" in msg:
        raise RuntimeError(msg["error"]["message"])
    return msg["result"]


def state(ed):
    return ctl(ed, "state")


def wait_for(fn, timeout=10):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if fn():
            return True
        time.sleep(0.1)
    return False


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

    def wait(self, rid, timeout=30):
        if not self.events[rid].wait(timeout):
            return None
        return self.results[rid]

    def rpc(self, method, params, timeout=30):
        return self.wait(self.send(method, params), timeout)

    def call_async(self, name, args):
        return self.send("tools/call", {"name": name, "arguments": args})

    def text(self, rid, timeout=30):
        r = self.wait(rid, timeout)
        if r is None:
            return None, None
        res = r["result"]
        return res["content"][0]["text"], res.get("isError")

    def call(self, name, args, timeout=30):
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
    ok("writable: yes" in doc and "free" in doc and EDITOR in doc, "doctor sees the editor: " + doc)

    # one free editor on this project: it attaches
    txt, err = m.call("start", {"brief": "Add a greeting.\n\nKeep it small.", "mode": "implement", "title": "greet"})
    ok(not err and "open in the user's %s" % EDITOR in txt, "start attaches the only editor: " + txt)
    sid = txt.split("`")[1]
    ok(state(A)["session"] == sid, "editor has the session")

    txt, err = m.call("brief", {"session": sid})
    ok("Keep it small." in txt and "MODE: implement" in txt, "brief: " + txt)

    txt, err = m.call("plan", {"session": sid, "items": [{"title": "greet", "files": ["src/app.py", "src/greet.py"]}]})
    ok(not err and "greet" in txt, "plan: %s" % txt)
    m.call("narrate", {"session": sid, "text": "I'll add a greet helper first, then call it from main."})
    log = " | ".join(state(A)["log"])
    ok("greet helper" in log, "narration in the activity panel: " + log)

    txt, err = m.call("write", {"session": sid, "path": "src/greet.py", "content": "def greet(name):\n    return 'hi ' + name\n"})
    ok(not err and read(os.path.join(project, "src/greet.py")) == "def greet(name):\n    return 'hi ' + name\n",
       "write: %s / %r" % (txt, read(os.path.join(project, "src/greet.py"))))
    txt, err = m.call("edit", {"session": sid, "path": "src/app.py", "old_string": "return 1", "new_string": "return 2"})
    ok(not err and "return 2" in read(os.path.join(project, "src/app.py")), "edit: %s" % txt)
    txt, err = m.call("read", {"session": sid, "path": "src/app.py", "focus_start": 1, "focus_end": 2, "why": "check"})
    ok(not err and "     2\t    return 2" in txt, "read: %s" % txt)

    # two edits in parallel are typed one after the other
    r1 = m.call_async("edit", {"session": sid, "path": "src/app.py", "old_string": "def main():", "new_string": "def main(argv=None):"})
    r2 = m.call_async("edit", {"session": sid, "path": "src/greet.py", "old_string": "'hi '", "new_string": "'hello '"})
    t1, e1 = m.text(r1)
    t2, e2 = m.text(r2)
    ok(not e1 and not e2 and "argv=None" in read(os.path.join(project, "src/app.py"))
       and "hello" in read(os.path.join(project, "src/greet.py")), "parallel edits: %s / %s" % (t1, t2))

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
    ctl(A, "message", "salute")
    txt, _ = m.text(rid)
    ok(txt and "salute" in txt, "say returns the reply: %s" % txt)

    # select code in the editor and ask: the agent gets path, lines, code and the question
    rid = m.call_async("say", {"session": sid, "message": "any questions?"})
    time.sleep(0.5)
    r = ctl(A, "askSelection", {"path": "src/app.py", "start": 1, "end": 2})
    st = state(A)
    ok(st["attachment"] == {"rel": "src/app.py", "s": 1, "e": 2}, "selection attached to the chat: %s" % st["attachment"])
    ctl(A, "message", "why is this here?")
    txt, _ = m.text(rid)
    ok(txt and "src/app.py, lines 1-2" in txt and "def main" in txt and "return 2" in txt and "```" in txt
       and "why is this here?" in txt, "selection and question reach the agent: %s" % txt)
    ok(state(A)["attachment"] is None, "attachment used up")
    ok(any("src/app.py:1-2" in l for l in state(A)["log"]), "the chat/log shows what was attached")

    # interrupting an edit while it's typed rolls it back; the edit then replays what was seen
    ctl(A, "play")
    ctl(A, "wpm", 60)
    before = read(os.path.join(project, "src/app.py"))
    rid = m.call_async("edit", {"session": sid, "path": "src/app.py", "old_string": "return 2",
                                "new_string": "return 2  # a fairly long trailing comment, typed slowly"})
    time.sleep(1.5)
    ctl(A, "message", "wait, why?")
    txt, _ = m.text(rid)
    ok(txt and "NOT APPLIED" in txt and "wait, why?" in txt, "interrupt mid-edit: %s" % txt)
    ok(read(os.path.join(project, "src/app.py")) == before, "interrupted edit not saved")
    ctl(A, "wpm", 60000)
    ctl(A, "play")

    # while paused, the user's own edits reach the agent before its next edit runs
    ctl(A, "pause")
    ctl(A, "userEdit", {"path": "src/app.py", "line": 0, "text": "# the user was here"})
    rid = m.call_async("edit", {"session": sid, "path": "src/app.py", "old_string": "return 2", "new_string": "return 3"})
    time.sleep(0.5)
    ok(m.wait(rid, 0.1) is None, "edit held while paused")
    ctl(A, "play")
    txt, _ = m.text(rid)
    ok(txt and "NOT executed" in txt and "# the user was here" in txt and "unsaved" in txt,
       "user's change reported before the edit: %s" % txt)
    txt, err = m.call("edit", {"session": sid, "path": "src/app.py", "old_string": "return 2", "new_string": "return 3"})
    content = read(os.path.join(project, "src/app.py"))
    ok(not err and "# the user was here" in content and "return 3" in content, "re-issued edit keeps the user's line: %r" % content)

    # done waits; ending the session releases it
    rid = m.call_async("done", {"session": sid, "summary": "Added greet."})
    time.sleep(0.5)
    ok(m.wait(rid, 0.1) is None, "done waits")
    ctl(A, "end")
    txt, _ = m.text(rid)
    ok(txt and "ended this pairup session" in txt, "end releases done: %s" % txt)
    ok(not os.path.exists(os.path.join(sockdir, "session-%s.json" % sid)), "session file removed")
    ok(state(A)["editorSession"] is None, "editor free again")

    # a tour: diagram, show waits for next, out-of-range stops refused
    B = start_editor("b", project)
    m_b = Mcp({"PAIRUP_EDITOR": B["socket"]})
    txt, err = m_b.call("start", {"brief": "Explain main.", "mode": "tour"})
    ok("whose terminal this agent runs in" in txt, "PAIRUP_EDITOR picks that editor even with others free: " + txt)
    sid_b = txt.split("`")[1]
    ok(state(B)["session"] == sid_b and state(A)["editorSession"] is None, "B has the tour, A doesn't")
    txt, err = m_b.call("diagram", {"session": sid_b, "nodes": [{"id": "m", "label": "main"}, {"id": "g", "label": "greet"}],
                                    "edges": [{"from": "m", "to": "g"}]})
    ok(not err and "Node ids" in txt, "diagram: %s" % txt)
    txt, err = m_b.call("show", {"session": sid_b, "path": "src/app.py", "start_line": 40, "end_line": 41, "explanation": "x"})
    ok(err and "lines 40-41 do not exist" in txt, "out-of-range stop refused: %s" % txt)
    rid = m_b.call_async("show", {"session": sid_b, "path": "src/app.py", "start_line": 1, "end_line": 2,
                                  "explanation": "The **entry point**.", "node": "m"})
    ok(wait_for(lambda: "YOUR TURN" in state(B)["status"]), "show waits for the user: %s" % state(B)["status"])
    ctl(B, "next")
    txt, _ = m_b.text(rid)
    ok(txt and "pressed next" in txt, "next answers show: %s" % txt)
    ctl(B, "end")

    # no session in this editor: a clear notice instead of an attachment
    r = ctl(B, "askSelection", {"path": "src/app.py", "start": 1, "end": 1, "text": "hello?"})
    ok(r.get("ok") is False and "no pairup session" in (r.get("notice") or ""), "no session: notice: %s" % r)
    ok(state(B)["attachment"] is None, "nothing attached without a session")

    # nothing tells which editor: the user picks with :Pairup <id> / "pairup: Attach"
    txt, err = m.call("start", {"brief": "Explain main.", "mode": "tour"})
    sid2 = txt.split("`")[1]
    ok("No editor attached yet" in txt and ":Pairup %s" % sid2 in txt, "ambiguous: asks the user: " + txt)
    rid = m.call_async("plan", {"session": sid2, "items": [{"title": "main", "files": ["src/app.py"]}]})
    time.sleep(1.5)
    ok(m.wait(rid, 0.1) is None, "the subagent waits for an editor")
    ctl(B, "claim", sid2)
    txt, err = m.text(rid, 15)
    ok(txt and not err and "main" in txt, "claimed editor serves the session: %s" % txt)
    ok(state(B)["session"] == sid2, "B has the session")
    ctl(B, "end")

    # telling the user it is their turn, and noticing a quiet agent (short thresholds via env)
    D = start_editor("d", project, env_extra={"PAIRUP_NOTIFY_AFTER": "0.5", "PAIRUP_QUIET_MINUTES": "0.05"})
    procs_d = procs[-1]
    m_d = Mcp({"PAIRUP_EDITOR": D["socket"]})
    txt, err = m_d.call("start", {"brief": "Explain main.", "mode": "tour"})
    sid_d = txt.split("`")[1]
    ok(state(D)["notifications"]["count"] == 0, "no notification before anything waits")
    rid = m_d.call_async("show", {"session": sid_d, "path": "src/app.py", "start_line": 1, "end_line": 2,
                                  "explanation": "The entry point.", "title": "entry"})
    ok(wait_for(lambda: "YOUR TURN" in state(D)["status"]), "stop waits")
    ok(state(D)["notifications"]["count"] == 0, "a stop does not notify at once")
    ok(wait_for(lambda: state(D)["notifications"]["count"] == 1, 5), "an idle stop notifies: %s" % state(D)["notifications"])
    n1 = state(D)["notifications"]["sent"][0]
    ok(n1["kind"] == "stop" and "entry" in n1["text"], "stop notification text: %s" % n1)
    ctl(D, "next")
    m_d.text(rid)
    # pressing next quickly: no notification for that stop
    rid = m_d.call_async("show", {"session": sid_d, "path": "src/app.py", "start_line": 1, "end_line": 1, "explanation": "Again."})
    ok(wait_for(lambda: "YOUR TURN" in state(D)["status"]), "second stop waits")
    ctl(D, "next")
    m_d.text(rid)
    time.sleep(1.0)
    ok(state(D)["notifications"]["count"] == 1, "answered in time: no notification (%s)" % state(D)["notifications"]["count"])
    # the agent goes quiet: it should be working, but no call arrives
    ok(wait_for(lambda: state(D)["quiet"], 10), "a quiet agent is flagged: %s" % state(D)["status"])
    ok("QUIET" in state(D)["status"], "status line says so: %s" % state(D)["status"])
    ok(any("quiet" in l for l in state(D)["log"]), "activity log says so")
    ok(wait_for(lambda: state(D)["notifications"]["count"] == 2, 3) and state(D)["notifications"]["sent"][-1]["kind"] == "quiet",
       "quiet notifies: %s" % state(D)["notifications"])
    time.sleep(1.5)
    ok(state(D)["notifications"]["count"] == 2, "quiet notifies once")
    m_d.call("narrate", {"session": sid_d, "text": "still here"})
    ok(not state(D)["quiet"], "the next call resets it")
    # asking and finishing notify at once
    rid = m_d.call_async("say", {"session": sid_d, "message": "which one?"})
    ok(wait_for(lambda: state(D)["notifications"]["count"] == 3, 3), "say notifies at once")
    ok(state(D)["notifications"]["sent"][-1]["kind"] == "say" and "which one?" in state(D)["notifications"]["sent"][-1]["text"], "say text")
    time.sleep(1.5)
    ok(not state(D)["quiet"], "a question waiting for the user is not quiet")
    ctl(D, "message", "this one")
    m_d.text(rid)
    rid = m_d.call_async("done", {"session": sid_d, "summary": "That was it."})
    ok(wait_for(lambda: state(D)["notifications"]["count"] == 4, 3) and state(D)["notifications"]["sent"][-1]["kind"] == "done",
       "done notifies at once: %s" % state(D)["notifications"])
    ctl(D, "end")
    m_d.text(rid)
    m_d.close()
    os.killpg(procs_d.pid, signal.SIGKILL)
    procs.remove(procs_d)

    # review mode: a tour of a diff (show with base)
    rev = os.path.join(tmp, "rev")
    os.makedirs(os.path.join(rev, "src"))
    old_calc = "def add(a, b):\n    return a + b\n\ndef sub(a, b):\n    return a - b\n\ndef mul(a, b):\n    return a * b\n"
    new_calc = ('def add(a, b):\n    """Add two numbers."""\n    return a + b\n\ndef mul(a, b):\n    return a * b * 1\n\n'
                'def div(a, b):\n    return a / b\n')
    for name, text in (("calc.py", old_calc), ("gone.py", "def gone():\n    return 'bye'\n"), ("same.py", "X = 1\n")):
        with open(os.path.join(rev, "src", name), "w") as fh:
            fh.write(text)
    g = lambda *a: subprocess.run(["git", "-C", rev, "-c", "user.name=t", "-c", "user.email=t@t"] + list(a), check=True, capture_output=True)
    g("init", "-q")
    g("add", "-A")
    g("commit", "-q", "-m", "base")
    with open(os.path.join(rev, "src", "calc.py"), "w") as fh:
        fh.write(new_calc)
    os.remove(os.path.join(rev, "src", "gone.py"))
    with open(os.path.join(rev, "src", "new.py"), "w") as fh:
        fh.write("def fresh():\n    return 42\n")
    E = start_editor("e", rev)
    m_r = Mcp({"PAIRUP_EDITOR": E["socket"]}, cwd=rev)
    txt, err = m_r.call("start", {"brief": "Review the working tree against HEAD.", "mode": "tour", "title": "review"})
    sid_r = txt.split("`")[1]

    def review_stop(args, settle=lambda st: st.get("review") is not None and (EDITOR == "nvim" or st["review"]["original"] is not None)):
        rid = m_r.call_async("show", dict(args, session=sid_r, explanation="Why this changed."))
        ok(wait_for(lambda: "YOUR TURN" in state(E)["status"], 15), "review stop waits: %s" % args["path"])
        wait_for(lambda: settle(state(E)), 10)
        st = state(E)
        ctl(E, "next")
        txt, err = m_r.text(rid)
        ok(txt and "pressed next" in txt, "review stop answered: %s" % txt)
        return st

    st = review_stop({"path": "src/calc.py", "start_line": 1, "end_line": 9, "base": "HEAD", "title": "calc"})
    rv = st["review"]
    if EDITOR == "nvim":
        ok(2 in rv["added"], "nvim: the new docstring line is marked added: %s" % rv)
        ok(6 in rv["changed"] and 7 not in rv["added"], "nvim: the changed lines are marked changed: %s" % rv)
        ok(any("def sub(a, b):" in d for d in rv["deleted"]) and any("return a - b" in d for d in rv["deleted"]),
           "nvim: the deleted function is shown in place: %s" % rv["deleted"])
        ok(any("return a * b" in d for d in rv["deleted"]), "nvim: the replaced line is shown as deleted")
        ok(all(r in rv["added"] + rv["changed"] for r in (8, 9)), "nvim: the appended function is marked: %s" % rv)
        ok(1 not in rv["added"] + rv["changed"] and 3 not in rv["added"] + rv["changed"], "nvim: unchanged lines are not marked: %s" % rv)
    else:
        ok(rv and rv["originalScheme"] == "pairup-base" and rv["original"] == old_calc, "vscode: diff against the old version: %s" % rv)
        ok(rv and rv["modifiedScheme"] == "file" and rv["modified"] == new_calc and "calc.py" in rv["label"], "vscode: working tree on the right: %s" % rv)

    st = review_stop({"path": "src/gone.py", "start_line": 1, "end_line": 2, "base": "HEAD", "title": "gone"})
    rv = st["review"]
    if EDITOR == "nvim":
        ok(len(rv["deleted"]) == 2 and "def gone" in rv["deleted"][0], "nvim: a deleted file is shown with every line deleted: %s" % rv)
    else:
        ok(rv and "def gone():" in rv["original"] and rv["modified"] == "" and rv["modifiedScheme"] == "pairup-base", "vscode: deleted file diff: %s" % rv)

    st = review_stop({"path": "src/new.py", "start_line": 1, "end_line": 2, "base": "HEAD", "title": "new"})
    rv = st["review"]
    if EDITOR == "nvim":
        ok(rv["added"] == [1, 2] and not rv["deleted"], "nvim: a new file is all added: %s" % rv)
    else:
        ok(rv and rv["original"] == "" and "def fresh" in rv["modified"] and rv["modifiedScheme"] == "file", "vscode: new file diff: %s" % rv)

    st = review_stop({"path": "src/same.py", "start_line": 1, "end_line": 1, "base": "HEAD", "title": "same"},
                     settle=lambda st: True)
    time.sleep(0.5)
    ok(not state(E)["review"] or (EDITOR == "nvim" and not any(state(E)["review"].values())),
       "an unchanged file has no marks / no diff: %s" % state(E)["review"])

    txt, err = m_r.call("show", {"session": sid_r, "path": "src/calc.py", "start_line": 1, "end_line": 2, "base": "no-such-ref", "explanation": "x"})
    ok(err and "does not exist" in txt and "merge-base" in txt, "unknown ref refused: %s" % txt)
    txt, err = m_r.call("show", {"session": sid_r, "path": "src/calc.py", "start_line": 1, "end_line": 2, "base": "--output=x", "explanation": "x"})
    ok(err and "base must be a git ref" in txt, "option-looking base refused: %s" % txt)
    txt, err = m_r.call("show", {"session": sid_r, "path": "src/nothing.py", "start_line": 1, "end_line": 2, "base": "HEAD", "explanation": "x"})
    ok(err and "File does not exist" in txt, "missing everywhere: %s" % txt)
    txt, err = m_r.call("show", {"session": sid_r, "path": "src/calc.py", "start_line": 1, "end_line": 99, "base": "HEAD", "explanation": "x"})
    ok(err and "do not exist" in txt, "out-of-range stop refused in review too: %s" % txt)
    ctl(E, "end")
    m_r.close()
    os.killpg(procs[-1].pid, signal.SIGKILL)
    procs.pop()

    # the editor dies mid-tour: started again, it re-attaches by itself and restores the view;
    # the stop the agent was waiting on comes again and replaces its copy
    D = start_editor("rc", project)
    md = Mcp({"PAIRUP_EDITOR": D["socket"]})
    txt, err = md.call("start", {"brief": "Tour.", "mode": "tour"})
    sid_d = txt.split("`")[1]
    md.call("plan", {"session": sid_d, "items": [{"id": "1", "title": "main", "files": ["src/app.py"]}, {"id": "2", "title": "greet", "files": ["src/greet.py"]}]})
    md.call("diagram", {"session": sid_d, "nodes": [{"id": "m", "label": "main"}, {"id": "g", "label": "greet"}], "edges": [{"from": "m", "to": "g"}]})
    rid = md.call_async("show", {"session": sid_d, "path": "src/app.py", "start_line": 1, "end_line": 2, "explanation": "one", "node": "m", "item": "1"})
    ok(wait_for(lambda: "YOUR TURN" in state(D)["status"]), "first stop up")
    ctl(D, "next")
    md.text(rid)
    rid = md.call_async("show", {"session": sid_d, "path": "src/greet.py", "start_line": 1, "end_line": 2, "explanation": "two", "node": "g", "item": "2"})
    ok(wait_for(lambda: "YOUR TURN" in state(D)["status"] and state(D)["stops"] == 2), "second stop up")
    time.sleep(0.6)  # let the view be saved
    proc_d = procs[-1]
    os.killpg(proc_d.pid, signal.SIGKILL)
    proc_d.wait()
    D2 = start_editor("rc", project, again=True)
    ok(wait_for(lambda: state(D2)["session"] == sid_d, 20), "restarted editor re-attached by itself: %s" % state(D2))
    ok(wait_for(lambda: "YOUR TURN" in state(D2)["status"], 20), "the waiting stop came back: %s" % state(D2)["status"])
    st = state(D2)
    ok(st["stops"] == 2 and st["plan"] == 2 and st["diagram"], "view restored without a duplicate stop: %s" % st)
    ctl(D2, "next")
    txt, _ = md.text(rid, 15)
    ok(txt and "pressed next" in txt, "next answers the agent's original call: %s" % txt)
    ctl(D2, "end")
    md.close()

    # same terminal tab wins (neovim in herdr)
    C = start_editor("c", tmp, kind="nvim", tab="w9:tT")
    m2 = Mcp({"HERDR_TAB_ID": "w9:tT"})
    txt, err = m2.call("start", {"brief": "x", "mode": "tour"})
    ok("this terminal tab" in txt, "same-tab editor chosen: " + txt)
    ok(state(C)["session"] == txt.split("`")[1], "C has the session")

    # the agent going away is noticed
    m2.close()
    ok(wait_for(lambda: "DISCONNECTED" in state(C)["status"], 5), "editor notices the agent went away")
    for x in (m, m_b):
        x.close()
finally:
    for p in procs:
        try:
            os.killpg(p.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    time.sleep(0.5)
    for p in procs:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    os.chmod(locked, 0o700)
    shutil.rmtree(tmp, ignore_errors=True)

print("hub (%s) ok" % EDITOR if fails == 0 else "hub (%s) FAILED: %d" % (EDITOR, fails))
sys.exit(1 if fails else 0)
