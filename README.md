# pairup

Watch the agent implement a design live in neovim, the way you'd watch a
colleague type, and stop it at any point to ask what it's doing.

You design with Claude Code or opencode as usual. When you say *"ok, let's
implement this"*, the `pairup` skill forks the session into neovim. It reuses
a neovim already open in that repo, or opens a new herdr tab or tmux window,
or prints the command to run. There the fork:

- types every edit character by character (default 100 wpm), following the
  cursor through the files;
- opens what it reads in reference splits, with the relevant lines highlighted,
  and keeps the file it just left on screen as context;
- keeps a plan panel up to date and flags files it touches outside the plan,
  or through the shell;
- streams its narration, shell commands and their output into an activity
  panel;
- logs the decisions it makes along the way, ready for the MR description.

**When you pause and change code yourself, the agent is told.** Your edits in
the editor (saved or not) and changes on disk made outside it, for example a
`git checkout` in another pane, are diffed and handed to the agent at its next
step:

- If that step would change code (an edit, a write or a shell command), it's
  held back, so the agent re-decides with your changes in view.
- Otherwise your changes are attached to its next tool result.

The agent is told to build on your changes, not revert them.

## Tour mode: learning a codebase

Ask *"show me how X works"* (or *"walk me through X, I want to change Y"*) and
the `pairup-tour` skill forks the session into neovim in **tour mode**. The
guide explores quietly, then:

- draws a **diagram** of the moving parts in a side window: boxes and arrows,
  laid out automatically. The box for the stop you're on is highlighted, and
  boxes you've already seen are marked;
- lists the **outline** of the tour;
- takes you to one **stop** at a time. Each stop opens the file with the
  important lines highlighted and puts an explanation beside them: what the
  code does, why it matters in the bigger picture, and how it connects to the
  previous stop.

Nothing moves on until you press **next** (`<leader>pn`, or `n` in the
panels):
- `<leader>pN` / `N` steps back through earlier stops without asking the agent.
- `<CR>` on a diagram box jumps to its stop, or asks the guide to show it.
- `<leader>pa` asks a question; the guide answers in the chat, and continuing
  resumes the tour.

Tours are read-only (edit/write are refused), so they start on their own.
When you know what to change, `<leader>pi` switches the same session to
implement mode with everything it just showed you in context. It works the
other way too: mid-implementation, switch to tour mode to have something
explained. `:PairupTour [question]` and `:PairupImplement [what]` do the same
from the command line.

## Install

```sh
./install.sh   # ~/.local/bin/pairup(+ -mcp-bridge), the nvim package, the pairup + pairup-tour skills for Claude Code and opencode
```

This needs neovim 0.11 or newer, python3 and curl, plus either `claude`
(Claude Code) or opencode v2. pairup looks for opencode at
`~/.opencode/bin/opencode` or on `PATH`; `vim.g.pairup_opencode_bin` overrides
both.

## Keys

| key | in the panels | what |
|---|---|---|
| `<leader>pp` | `<Space>` | Play or pause. Starts the agent the first time. |
| `<leader>pa` | `a` | Pause and chat. Your message reaches the agent at its next step. If it's mid-edit, the edit rolls back, and after you continue it replays instantly up to where it stopped. |
| `<leader>pc` | | Continue (or `<C-c>` in the chat). |
| `<leader>pn` | `n` | Tour: next stop. |
| `<leader>pN` | `N` | Tour: previous stop (local, no agent round trip). |
| `<leader>pi` | | Switch between tour and implement mode; asks what to explain or build. |
| `<leader>ps` | `s` | Finish the current edit instantly. |
| `<leader>pf` | `f` | Fast-forward: each press doubles the typing speed, up to ×16. |
| `<leader>pF` | `F` | Back to normal speed. |
| `<leader>pm` | | Pick a model (`:ChooseModel <name>` also works). |
| `<leader>pt` | | Quickfix list of every file read, edited or changed by the shell. |
| `<leader>pd` | | The decision log. |
| `<leader>pb` | | Back to design: the agent summarises what it built and deviations, and the summary is posted into the design session's pane, which comes to the front. |
| `<leader>px` | | Stop the agent. |
| `<leader>p?` | `?` | Show the keys. |

A key is skipped if your config already maps it. Change keys with
`require('pairup').setup({ keys = { toggle = '<F5>', ... }, panel_keys = {...}, wpm = 100 })`
or `vim.g.pairup_config`. Every key also has a command: `:PairupPlay`, `:PairupPause`,
`:PairupToggle`, `:PairupAsk`, `:PairupContinue`, `:PairupNext`, `:PairupPrev`,
`:PairupTour [question]`, `:PairupImplement [what]`, `:PairupSkip`,
`:PairupFaster`, `:PairupNormalSpeed`, `:PairupSpeed <wpm>`,
`:PairupModel`/`:ChooseModel`, `:PairupTrail`, `:PairupDecisions`,
`:PairupBack`, `:PairupStop`, `:PairupHelp`, and `:Pairup [session]` to open a
handoff by hand.

Permission prompts (shell commands your agent settings don't already allow)
appear as a float: `y` allows, `a` always allows, `n` denies, `m` denies with a
message.

## How it works

**Claude Code.** Neovim runs `claude -p --resume <design> --fork-session`
headless with the stream-json control protocol and answers everything over
that one pipe:

- **Tools.** The pairup tools are an in-process MCP server. Claude's own
  Read/Edit/Write tools are disabled.
- **Hooks.** PreToolUse (the gate) and PostToolUse (notes on results) arrive as
  hook callbacks.
- **Permissions.** These come through `--permission-prompt-tool stdio`.
- **Streaming.** Text streams in via `--include-partial-messages`.
- **Rules.** The pairup rules go in with `--append-system-prompt` and
  `--system-prompt-snapshot off`. Without the second flag, a resumed session
  replays its recorded prompt and ignores the appended rules.

**opencode v2.** pairup uses the background service your TUI uses. It owns the
sessions, which is why it's the one that can fork them:

- **Fork.** It forks the design session, then gives the fork a permission
  ruleset that asks for everything and denies the built-in read/edit tools.
  Every `permission.asked` event is the gate.
- **Tools.** It registers the pairup tools as a local MCP server for the project
  (with code mode off). The server process, `pairup-mcp-bridge`, connects back
  into neovim over a unix socket. It is removed again when you stop.
- **Rules.** The pairup rules go in as a durable session instruction entry.
- **Events.** It follows `/api/event`, which streams text, tool calls, cost and
  execution state.

State (handoffs, decision logs, `pairup.log`) lives in `~/.local/state/pairup`,
or `$PAIRUP_STATE_DIR` if set.

## Tests

```sh
nvim --headless -u NONE -l tests/test_diff.lua      # diff engine, randomised
nvim --headless -u NONE -l tests/test_tools.lua     # edit/write/read/interrupt/resume/skip/multi-repo
nvim --headless -u NONE -l tests/test_tracker.lua   # user changes reach the agent; shell writes flagged
nvim --headless -u NONE -l tests/test_tour.lua      # diagram layout, show/next/back/questions, mode gate
tests/e2e.sh                                        # real Claude Code (haiku)
tests/e2e_opencode.sh                               # real opencode v2 (MODEL=provider/model, default OpenRouter haiku)
tests/e2e_tour.sh                                   # a real tour of a small notes app (AGENT=claude|opencode)
```

The end-to-end runs cover the whole loop: design, handoff, plan, typed edits,
an interrupt mid-edit with a chat, a pause in which the "user" edits a file,
and a check that the agent was told and kept the edit.
