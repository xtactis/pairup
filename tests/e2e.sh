#!/usr/bin/env bash
# End-to-end with a real agent: a tiny notes app, a headless editor playing the
# user (tests/e2e.lua), and the main agent asked to use a pairup skill.
#   AGENT=claude|opencode  MODE=tour|implement|review  [MODEL=...]  [EDITOR_UNDER_TEST=nvim|vscode]  tests/e2e.sh [workdir]
# Uses project-local config and a private socket dir: your own setup is untouched.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
AGENT="${AGENT:-opencode}"
MODE="${MODE:-tour}"
work="${1:-$(mktemp -d)}"
mkdir -p "$work/notes" && cd "$work" && git init -q . 2>/dev/null || true
export PAIRUP_SOCKET_DIR="$(mktemp -d /tmp/pairup-e2e.XXXX)" E2E_MARKS="$work/.marks" PAIRUP_STATE_DIR="$work/.state"
mkdir -p "$E2E_MARKS"
printf '.sock/\n.marks/\n.state/\n*.log\nopencode.json\n.opencode/\n' >> .git/info/exclude

cat > notes/cli.py <<'EOF'
import argparse
from notes.store import NoteStore
from notes.config import load_config


def main(argv=None):
    p = argparse.ArgumentParser(prog="notes")
    sub = p.add_subparsers(dest="cmd", required=True)
    add = sub.add_parser("add")
    add.add_argument("text")
    sub.add_parser("list")
    args = p.parse_args(argv)
    store = NoteStore(load_config().path)
    if args.cmd == "add":
        note = store.add(args.text)
        print(f"saved #{note.id}")
    else:
        for n in store.all():
            print(f"{n.id:>3}  {n.text}")


if __name__ == "__main__":
    main()
EOF
cat > notes/config.py <<'EOF'
import os
from dataclasses import dataclass


@dataclass
class Config:
    path: str


def load_config():
    base = os.environ.get("NOTES_HOME") or os.path.expanduser("~/.notes")
    return Config(path=os.path.join(base, "notes.jsonl"))
EOF
cat > notes/store.py <<'EOF'
import json
import os
import time
from dataclasses import dataclass, asdict


@dataclass
class Note:
    id: int
    text: str
    created: float


class NoteStore:
    def __init__(self, path):
        self.path = path

    def all(self):
        if not os.path.exists(self.path):
            return []
        with open(self.path) as f:
            return [Note(**json.loads(line)) for line in f if line.strip()]

    def add(self, text):
        notes = self.all()
        note = Note(id=(notes[-1].id + 1) if notes else 1, text=text.strip(), created=time.time())
        self._append(note)
        return note

    def _append(self, note):
        os.makedirs(os.path.dirname(self.path), exist_ok=True)
        tmp = self.path + ".lock"
        for _ in range(50):
            try:
                fd = os.open(tmp, os.O_CREAT | os.O_EXCL)
                break
            except FileExistsError:
                time.sleep(0.01)
        else:
            raise TimeoutError("notes file is locked")
        try:
            with open(self.path, "a") as f:
                f.write(json.dumps(asdict(note)) + "\n")
        finally:
            os.close(fd)
            os.remove(tmp)
EOF
touch notes/__init__.py
git add -A && git -c user.email=t@t -c user.name=t commit -qm init

if [ "$MODE" = review ]; then
  # an uncommitted change on top of the commit above: notes get tags
  python3 - <<'PY'
import re
p = "notes/store.py"; s = open(p).read()
s = s.replace("from dataclasses import dataclass, asdict", "from dataclasses import dataclass, field, asdict")
s = s.replace("    created: float\n", "    created: float\n    tags: list = field(default_factory=list)\n")
s = s.replace("    def add(self, text):", "    def add(self, text, tags=()):")
s = s.replace("text=text.strip(), created=time.time())", "text=text.strip(), created=time.time(), tags=list(tags))")
open(p, "w").write(s)
p = "notes/cli.py"; s = open(p).read()
s = s.replace('    add.add_argument("text")\n', '    add.add_argument("text")\n    add.add_argument("--tag", action="append", default=[])\n')
s = s.replace("store.add(args.text)", "store.add(args.text, args.tag)")
open(p, "w").write(s)
PY
  default_ask="I just added tags to notes ('notes add TEXT --tag T') and haven't committed it. Walk me through what changed since the last commit, I want to review it before I commit. Use the pairup-review skill."
elif [ "$MODE" = tour ]; then
  default_ask="Show me how adding a note works in this repo, from the command line to the file on disk. I want to add tags to notes later. Use the pairup-tour skill."
else
  default_ask="We agreed on this design: notes get an optional list of tags. 'notes add TEXT --tag T' (repeatable) stores them on the Note (field tags: list[str], default empty; old lines without tags must still load), and 'notes list --tag T' shows only notes with that tag. Keep it small, no new files. Let's implement it: use the pairup skill."
fi
ASK="${ASK:-$default_ask}"

# the editor, playing the user
[ "$AGENT" = opencode ] && [ "$MODE" = implement ] && export E2E_EXPECT_RELAY=1
if [ "${EDITOR_UNDER_TEST:-nvim}" = vscode ]; then
  ud="$work/.vscode-profile"
  mkdir -p "$ud/User"
  echo '{"security.workspace.trust.enabled": false, "workbench.startupEditor": "none", "pairup.wpm": 3000, "pairup.autostart": true}' > "$ud/User/settings.json"
  printf '.vscode-profile/\n' >> .git/info/exclude
  PAIRUP_TEST=1 setsid code --ozone-platform=headless --user-data-dir "$ud" --extensions-dir "$ud/ext" \
    --extensionDevelopmentPath="$here/editors/vscode" --disable-extensions --new-window --wait "$work" >/dev/null 2>&1 &
  code_pid=$!
  python3 "$here/tests/e2e_drive.py" "$PAIRUP_SOCKET_DIR" "$E2E_MARKS" > "$work/nvim.log" 2>&1 &
  nvim_pid=$!
else
  nvim --headless -u NONE -l "$here/tests/e2e.lua" > "$work/nvim.log" 2>&1 &
  nvim_pid=$!
fi
for _ in $(seq 100); do [ -e "$E2E_MARKS/editor-ready" ] && break; sleep 0.1; done

agent_log="$work/agent.log"
if [ "$AGENT" = opencode ]; then
  OC="${OPENCODE_BIN:-$HOME/.opencode/bin/opencode}"
  MODEL="${MODEL:-openrouter/anthropic/claude-haiku-5.5}"
  python3 "$here/tests/e2e_config.py" opencode "$work"
  # `opencode run` returns only when the session and its background subagent are idle,
  # so run it in the background and talk to the main session while the subagent works
  "$OC" run --auto -m "$MODEL" --format json </dev/null "$ASK" > "$agent_log" 2>&1 &
  run_pid=$!
  sid=""
  for _ in $(seq 300); do
    sid=$(python3 -c 'import json,sys
for l in open(sys.argv[1]):
    try: o=json.loads(l)
    except ValueError: continue
    if o.get("sessionID"): print(o["sessionID"]); break' "$agent_log" 2>/dev/null || true)
    [ -n "$sid" ] && break; sleep 1
  done
  echo "main session: $sid"
  if [ "$MODE" = implement ]; then
    # a design change while the subagent works: the main agent should relay it
    for _ in $(seq 600); do { [ -e "$E2E_MARKS/first-edit" ] || [ -e "$E2E_MARKS/editor-done" ]; } && break; sleep 1; done
    echo "--- $(date +%T) sending a design change to the main session"
    "$OC" run --auto -s "$sid" -m "$MODEL" --format json </dev/null \
      "Change of plan: name the CLI option --label instead of --tag (and the field labels). Relay it to the pairup subagent; don't change code yourself." \
      > "$work/agent2.log" 2>&1 &
  fi
else
  MCP=$(python3 "$here/tests/e2e_config.py" claude-mcp "$work")
  AGENTS=$(python3 "$here/tests/e2e_config.py" claude-agents "$work")
  claude -p --model "${MODEL:-haiku}" --mcp-config "$MCP" --strict-mcp-config --agents "$AGENTS" \
    --allowedTools "mcp__pairup,Read,Grep,Glob,Bash,Agent,Skill" --output-format stream-json --verbose \
    </dev/null "$ASK" > "$agent_log" 2>&1 || true
fi
echo "--- main agent finished its turn; waiting for the editor"
for _ in $(seq 900); do [ -e "$E2E_MARKS/editor-done" ] && break; kill -0 $nvim_pid 2>/dev/null || break; sleep 1; done
kill $nvim_pid 2>/dev/null || true
[ -n "${code_pid:-}" ] && kill -9 -- -$code_pid 2>/dev/null || true
[ -n "${run_pid:-}" ] && kill $run_pid 2>/dev/null || true
cat "$work/nvim.log"
echo "--- git status"
git status --porcelain
git diff --stat
