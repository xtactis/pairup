#!/usr/bin/env bash
# Symlink pairup into place: CLI, neovim package, Claude Code skill.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
chmod +x "$here/bin/pairup"
mkdir -p ~/.local/bin ~/.local/share/nvim/site/pack/pairup/start ~/.claude/skills
ln -sfn "$here/bin/pairup" ~/.local/bin/pairup
ln -sfn "$here" ~/.local/share/nvim/site/pack/pairup/start/pairup
ln -sfn "$here/skill/pairup" ~/.claude/skills/pairup
ln -sfn "$here/skill/pairup-tour" ~/.claude/skills/pairup-tour
# opencode reads skills from ~/.config/opencode/skills
if [ -d ~/.config/opencode ]; then
  mkdir -p ~/.config/opencode/skills
  ln -sfn "$here/skill/pairup" ~/.config/opencode/skills/pairup
  ln -sfn "$here/skill/pairup-tour" ~/.config/opencode/skills/pairup-tour
fi
ln -sfn "$here/bin/pairup-mcp-bridge" ~/.local/bin/pairup-mcp-bridge
echo "installed: ~/.local/bin/pairup, nvim package 'pairup', skills 'pairup' and 'pairup-tour' (Claude Code + opencode)"
