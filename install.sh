#!/usr/bin/env bash
# Install pairup: CLI, neovim package, skills, the `pairup` subagent and the
# MCP server registration for Claude Code and opencode.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
chmod +x "$here/bin/pairup"
mkdir -p ~/.local/bin ~/.local/share/nvim/site/pack/pairup/start ~/.claude/skills
ln -sfn "$here/bin/pairup" ~/.local/bin/pairup
ln -sfn "$here" ~/.local/share/nvim/site/pack/pairup/start/pairup
ln -sfn "$here/skill/pairup" ~/.claude/skills/pairup
ln -sfn "$here/skill/pairup-tour" ~/.claude/skills/pairup-tour
ln -sfn "$here/skill/pairup-review" ~/.claude/skills/pairup-review
# opencode reads skills from ~/.config/opencode/skills
if [ -d ~/.config/opencode ]; then
  mkdir -p ~/.config/opencode/skills
  ln -sfn "$here/skill/pairup" ~/.config/opencode/skills/pairup
  ln -sfn "$here/skill/pairup-tour" ~/.config/opencode/skills/pairup-tour
  ln -sfn "$here/skill/pairup-review" ~/.config/opencode/skills/pairup-review
fi
rm -f ~/.local/bin/pairup-mcp-bridge # from older versions
"$here/bin/pairup" install "$@"
