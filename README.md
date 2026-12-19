# pairup

Watch the agent implement a design live in neovim, the way you'd watch a
colleague type, and stop it at any point to ask what it's doing.

You design with Claude Code as usual. When you say *"ok, let's implement this"*,
the `pairup` skill forks the session into neovim. It opens in a new herdr tab
or tmux window, or prints the command to run. There the fork:

- types every edit character by character (default 100 wpm), following the
  cursor through the files;
- opens what it reads in reference splits, with the relevant lines highlighted;
- keeps a plan panel up to date and flags files it touches outside the plan;
- writes short narration to an activity panel, along with its shell commands
  and their output;
- logs the decisions it makes along the way (`:PairupDecisions`), ready for
  the MR description.

The design session stays as it was, so you can go back to it.

## Install

```sh
./install.sh   # symlinks ~/.local/bin/pairup, the nvim package, and the Claude Code skill
```

This needs `claude` (Claude Code) on `PATH`, plus neovim 0.11 or newer and
python3.

## Use

1. Design in Claude Code.
2. Say "let's implement this" (or run `/pairup`). Claude writes a short handoff
   note, then runs `pairup handoff <session>`.
3. In neovim, press `<leader>pp` or run `:PairupPlay`.

| command | key | what |
|---|---|---|
| `:PairupPlay` / `:PairupPause` / `:PairupToggle` | `<leader>pp` | Run or hold the agent. When paused, typing stops mid-edit and the next tool call waits. |
| `:PairupAsk` | `<leader>pa` | Pause and open the chat modal. Your message reaches the agent at its next step. If it's mid-edit, the edit is rolled back and re-issued after you continue. |
| `:PairupContinue` | `<leader>pc` / `<C-c>` in the chat | Close the chat and carry on. |
| `:PairupSkip` | `<leader>ps` | Type the current edit instantly. |
| `:PairupSpeed 250` | | Set the typing speed in wpm. |
| `:PairupModel sonnet` / `:ChooseModel …` | | Switch model; takes effect from the next request. |
| `:PairupTrail` | `<leader>pt` | Quickfix list of every file read or edited, in order. |
| `:PairupDecisions` | | Open the decision log. |
| `:PairupStop` | | Kill the agent. |
| `:Pairup [session]` | | Open a handoff by hand (defaults to the latest). |

Keys are only mapped if they're free. Configure them with
`require('pairup').setup({ wpm = 100, keys = { toggle = '<leader>pp', ... } })`
or `vim.g.pairup_config`.

While paused, look around freely: all touched files stay open as buffers.
If you change a file the agent is in the middle of typing, its edit stops and
it re-reads the file. Your edits to other files are simply what it sees on its
next read.

Permission prompts (for example a Bash command your Claude Code settings don't
already allow) appear as a float: `y` allows, `a` always allows, `n` denies,
`m` denies with a message.

## How it works

Neovim runs `claude -p --resume <design> --fork-session` headless with the
stream-json control protocol and answers everything over that one pipe:

- **Tools.** pairup provides `plan`, `check`, `read`, `edit`, `write`,
  `log_decision` and `say` as an in-process MCP server. Claude's own
  `Read`/`Edit`/`Write` tools are disabled, so every change goes through the
  editor.
- **Gate.** A PreToolUse hook callback holds every tool call while you're
  paused. It also delivers your chat message as the tool's rejection reason,
  and the agent answers through `say`, which blocks until you reply or
  continue.
- **Permissions.** These come through `--permission-prompt-tool stdio`.
- **Rules.** The pairup rules go in with `--append-system-prompt` and
  `--system-prompt-snapshot off`. Without the second flag, a resumed session
  replays its recorded system prompt and ignores the appended rules.

State (handoffs, decision logs, `pairup.log`) lives in `~/.local/state/pairup`.

## Tests

```sh
nvim --headless -u NONE -l tests/test_diff.lua    # diff engine, randomised
nvim --headless -u NONE -l tests/test_tools.lua   # edit/write/read/interrupt/skip/multi-repo
tests/e2e.sh                                      # real Claude (haiku): design → handoff → implement, with an interrupt and a 70 s pause
```

## Not yet

- An opencode adapter. `adapters/claude.lua` is the only adapter so far. The
  opencode server API has the needed pieces: session fork, a per-session model
  endpoint, local MCP and permission rules.
- Reusing a neovim already running in the repo, instead of opening a new tab.
- `:PairupBack`: sending a summary back to the design session.
- A file watcher to flag changes made outside the tools, for example by
  `sed -i` in Bash. Today that is covered only by the rules and the Bash
  permission prompts.
- Live streaming of narration as it's generated; it currently appears one
  block at a time.
