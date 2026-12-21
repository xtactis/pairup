#!/usr/bin/env python3
"""Plays the user in an editor through its test hook (PAIRUP_TEST=1); used by
tests/e2e.sh for VS Code: presses next, asks one question, continues after say,
and ends the session at done. Usage: e2e_drive.py <socket dir> <marks dir>"""
import glob
import json
import os
import socket
import sys
import time

sockdir, marks = sys.argv[1], sys.argv[2]


def touch(name):
    open(os.path.join(marks, name), "w").close()


def ctl(ed, cmd, arg=None):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(10)
    s.connect(ed["socket"])
    s.sendall((json.dumps({"id": 1, "method": "test", "params": {"cmd": cmd, "arg": arg}}) + "\n").encode())
    msg = json.loads(s.makefile("rb").readline())
    s.close()
    return msg.get("result")


ed = None
for _ in range(600):
    for f in glob.glob(os.path.join(sockdir, "editor-*.json")):
        try:
            info = json.load(open(f))
            if os.path.exists(info["socket"]):
                ed = info
        except (OSError, ValueError):
            pass
    if ed:
        break
    time.sleep(0.1)
if not ed:
    sys.exit("no editor registered")
touch("editor-ready")
deadline = time.time() + 900
while time.time() < deadline and not ctl(ed, "state")["session"]:
    time.sleep(1)
st = ctl(ed, "state")
print("attached:", st["session"], st["mode"], flush=True)
asked, said, seen = False, 0, 0
while time.time() < deadline:
    st = ctl(ed, "state")
    status = st["status"]
    log = st["log"]
    for line in log[seen:]:
        if line.startswith(("📍", "✎", "💬", "↪", "◇", "☰")):
            print("  " + line.replace("\n", " ")[:220], flush=True)
    seen = len(log)
    if "DISCONNECTED" in status:
        print("agent disconnected")
        break
    if "YOUR TURN" in status:
        if st["stops"] == 2 and not asked:
            asked = True
            ctl(ed, "message", "Wait, what happens if two processes add a note at the same moment?")
        elif st["stops"] >= 12:
            print("too many stops; ending")
            ctl(ed, "end")
            break
        else:
            ctl(ed, "next")
    elif "DONE" in status:
        print("done; ending the session", flush=True)
        ctl(ed, "end")
        break
    elif "WAITING FOR YOU" in status:
        said += 1
        ctl(ed, "continue")
    time.sleep(1)
st = ctl(ed, "state")
print("stops:", st["stops"], "say answers:", said)
print("activity (tail):\n" + "\n".join(st["log"][-30:]))
touch("editor-done")
