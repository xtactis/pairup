#!/usr/bin/env bash
# End-to-end: make a tiny design session with haiku, hand it off, implement it in headless nvim.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work="${1:-$(mktemp -d)}"
mkdir -p "$work" && cd "$work" && git init -q . 2>/dev/null || true
export XDG_STATE_HOME="$work/.state"

sid=$(claude -p --model haiku --output-format json </dev/null \
  "${DESIGN:-We're designing a tiny Python CLI greet.py: it prints 'Hello, <name>!' for a positional name, \
and a --shout flag uppercases the output. Plus test_greet.py with unittest covering both cases. \
Don't implement anything yet; just confirm the design in 3 short bullets.}" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_id"])')
echo "design session: $sid"

env -u HERDR_ENV -u TMUX "$here/bin/pairup" handoff "$sid" --model haiku
PAIRUP_SESSION="$sid" timeout 900 nvim --headless -u NONE -l "$here/tests/e2e.lua"
echo "--- files"
for f in greet.py test_greet.py; do echo "== $f"; cat "$f" 2>/dev/null || echo MISSING; done
echo "--- run tests"
python3 -m unittest -q test_greet 2>&1 | tail -3
echo "--- decisions"
cat "$XDG_STATE_HOME"/pairup/sessions/*/decisions.md 2>/dev/null || echo "(none)"
