#!/usr/bin/env bash
# End-to-end tour: a tiny notes app, a "show me how saving works" session, then
# the tour in headless nvim. AGENT=claude (haiku) or AGENT=opencode (MODEL).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
AGENT="${AGENT:-claude}"
work="${1:-$(mktemp -d)}"
mkdir -p "$work/notes" && cd "$work" && git init -q . 2>/dev/null || true
echo .state/ >> .git/info/exclude
export PAIRUP_STATE_DIR="$work/.state/pairup"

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

ASK="${ASK:-Show me how adding a note works in this repo, from the command line to the file on disk. I want to add tags to notes later.}"
if [ "$AGENT" = opencode ]; then
  OC="${OPENCODE_BIN:-$HOME/.opencode/bin/opencode}"
  MODEL="${MODEL:-openrouter/anthropic/claude-haiku-5.5}"
  sid=$("$OC" run --archived -m "$MODEL" --format json </dev/null "$ASK Reply with one line acknowledging; don't explain yet." \
    | python3 -c 'import json,sys
for l in sys.stdin:
    try: o=json.loads(l)
    except ValueError: continue
    if o.get("sessionID"): print(o["sessionID"]); break')
  env -u HERDR_ENV -u TMUX "$here/bin/pairup" tour "$sid" --agent opencode --cwd "$work" --model "$MODEL"
else
  sid=$(claude -p --model haiku --output-format json </dev/null "$ASK Reply with one line acknowledging; don't explain yet." \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_id"])')
  env -u HERDR_ENV -u TMUX "$here/bin/pairup" tour "$sid" --model haiku
fi
echo "session: $sid"
PAIRUP_SESSION="$sid" timeout 900 nvim --headless -u NONE -l "$here/tests/e2e_tour.lua"
echo "--- git status (must be clean)"
git status --porcelain
