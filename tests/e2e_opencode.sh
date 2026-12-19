#!/usr/bin/env bash
# End-to-end against the opencode v2 background service.
# MODEL defaults to a cheap Claude through OpenRouter.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
OC="${OPENCODE_BIN:-$HOME/.opencode/bin/opencode}"
MODEL="${MODEL:-openrouter/anthropic/claude-haiku-5.5}"
work="${1:-$(mktemp -d)}"
mkdir -p "$work" && cd "$work" && git init -q . 2>/dev/null || true
export PAIRUP_STATE_DIR="$work/.state/pairup"

sid=$("$OC" run --archived -m "$MODEL" --format json </dev/null \
  "${DESIGN:-We're designing a tiny Python CLI greet.py: it prints 'Hello, <name>!' for a positional name, \
and a --shout flag uppercases the output. Plus test_greet.py with unittest covering both cases. \
Don't implement anything yet; just confirm the design in 3 short bullets.}" \
  | python3 -c 'import json,sys
for l in sys.stdin:
    try: o=json.loads(l)
    except ValueError: continue
    if o.get("sessionID"): print(o["sessionID"]); break')
echo "design session: $sid"
env -u HERDR_ENV -u TMUX "$here/bin/pairup" handoff "$sid" --agent opencode --cwd "$work" --model "$MODEL"
PAIRUP_SESSION="$sid" PAIRUP_E2E_PAUSE="${PAUSE:-20}" \
  timeout 900 nvim --headless -u NONE -l "$here/tests/e2e.lua"
echo "--- files"
for f in greet.py test_greet.py; do echo "== $f"; cat "$f" 2>/dev/null || echo MISSING; done
echo "--- run tests"
python3 -m unittest -q test_greet 2>&1 | tail -3
