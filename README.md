# pairup

Watch an agent implement a design live in your editor, the way you'd watch a
colleague type, and stop it at any point to ask what it's doing. Or have it
walk you through how some code works, one stop at a time.

## Quick start

You need python3, [Claude Code](https://claude.com/claude-code) or
[opencode](https://opencode.ai) v2, and neovim 0.11+ or VS Code 1.90+.

```sh
git clone <this repo> ~/src/pairup && cd ~/src/pairup
./install.sh               # see "Install" below for exactly what it changes
opencode service restart   # opencode only; then restart Claude Code / opencode
```

Open your editor next to the agent: neovim in the same herdr/tmux tab, or run
the agent in VS Code's integrated terminal. Then, in the agent:

- *"show me how X works in this repo"*: a guided tour in the editor; press
  `<leader>pn` for the next stop;
- after a design discussion, *"ok, let's implement this"*: press `<leader>pp`
  in the editor to start watching it typed out.

(In VS Code the keys are `Ctrl+Alt+P` then a letter, or the buttons in the
pairup side panel; see [VS Code](#vs-code).)

If nothing shows up in the editor, ask the agent to run `pairup doctor`.
lazy.nvim users can also add `{ '<you>/pairup', build = './install.sh' }`.

You design with Claude Code or opencode as usual. When you say *"ok, let's
implement this"* (or *"show me how X works"*), your agent writes a brief of
the conversation and starts the `pairup` subagent in the background. The
subagent works in the editor next to it:

- types every edit character by character (default 100 wpm), following the
  cursor through the files;
- opens what it reads in reference splits, with the relevant lines highlighted;
- keeps a plan panel up to date and flags files it touches outside the plan;
- narrates what it's about to do and why in an activity panel;
- logs the decisions it makes along the way, ready for the MR description.

Your main conversation stays free. Keep talking to it while the subagent works;
if the design changes, it relays the change (the `relay` tool), and the
subagent adjusts its plan at its next step. `<leader>pb` shows the brief and
every update relayed since.

**When you pause and change code yourself, the agent is told.** Your edits in
the editor (saved or not) and changes on disk made outside it are diffed and
handed to the agent at its next step. If that step is an edit, it's turned
back so the agent re-decides with your changes in view; otherwise your
changes are attached to its result. The agent builds on them; it doesn't
revert them.

## Tour mode: learning a codebase

Ask *"show me how X works"* (or *"walk me through X, I want to change Y"*) and
the `pairup-tour` skill starts the subagent in **tour mode**. It explores
quietly, then:

- draws a **diagram** of the moving parts in a side window, laid out
  automatically: in neovim with rounded box-drawing characters (the stop you're
  on is filled in, visited boxes get a green border), in VS Code as an SVG
  drawing in the side panel (the current box and its arrows are highlighted,
  visited boxes get a ✓). Click a box, or `<CR>` on it in neovim, to go to its
  stop;
- lists the **outline** of the tour;
- takes you to one **stop** at a time: the file, with the important lines
  highlighted and an explanation beside them.

Nothing moves on until you press **next** (`<leader>pn`, or `n` in the
panels). `<leader>pN` steps back locally, `<CR>` on a diagram box jumps to its
stop, and `<leader>pa` asks a question. Tours are read-only. `<leader>pi`
switches the session between tour and implement mode. In neovim the diagram's
colours are highlight groups you can override: `PairupDiagramBorder`,
`PairupDiagramLabel`, `PairupDiagramDetail`, `PairupDiagramEdge`,
`PairupDiagramArrow`, `PairupDiagramEdgeLabel`, `PairupDiagramActive` and
`PairupDiagramSeen`.

When the subagent is finished it calls `done` and waits: ask a follow-up,
switch modes, or end the session with `<leader>px`.

## VS Code

The extension in `editors/vscode` does what the neovim plugin does: live typing
with highlights, reference files beside the code, tour stops, your own edits
reported to the agent, and a **pairup** side panel with the status, buttons,
stop notes, the diagram (click a box to go to its stop), the plan, activity and
the chat.

- **Install**: `./install.sh` installs it when `code` is on your PATH
  (`pairup install vscode` does just that). It builds a `.vsix` from the
  compiled JavaScript in the repo, so it needs no node. Reload open windows
  afterwards.
- **Remote / devbox**: it is a workspace extension, so it runs on the machine
  with the code, next to the agent. Run `./install.sh` in a VS Code terminal
  on the devbox; `code` there installs into the remote server.
- **Pairing**: VS Code's integrated terminals get `PAIRUP_EDITOR` set to the
  window's socket, so an agent started in one pairs with that window, however
  many windows are open. (Neovim does the same for `:terminal`.)
- **Keys**: `Ctrl+Alt+P` (`Cmd+Alt+P` on macOS), then `P` play/pause, `A` ask,
  `C` continue, `N` / `Shift+N` next/previous stop, `I` switch mode, `S` skip,
  `F` / `Shift+F` faster/normal speed, `B` brief, `X` end. In the side panel,
  single keys work too (space, a, n, N, s, f, i, b). Every action is also a
  "pairup: …" command, and "pairup: Attach a waiting session" is `:Pairup`.
- **Settings**: `pairup.wpm`, `pairup.autostart`, `pairup.socketDir`.
- **Developing it**: `cd editors/vscode && npm install && npm run compile`;
  commit `out/` (the installer packages it as is).

## Sandboxes

pairup starts no agents and changes no permissions. Your Claude Code or
opencode starts `pairup mcp` like any other local MCP server, so it runs
wherever the harness runs it, inside whatever sandbox the harness is in.
Before the editor reads or writes a file for the agent, `pairup mcp` checks
from inside that sandbox that it may do so itself (it opens the file for
reading, or for writing). If the sandbox says no, the call fails and the
editor never touches the file. The subagent's own shell commands and their
permission prompts go through your harness as usual.

## Install

```sh
./install.sh
```

This links `~/.local/bin/pairup`, the neovim package and the `pairup` and
`pairup-tour` skills, then runs `pairup install`. That:

- writes the `pairup` subagent (`~/.claude/agents/pairup.md` and/or
  `~/.config/opencode/agents/pairup.md`), whose instructions are
  `agents/rules.md`; it can't use the built-in edit tools;
- registers the MCP server: `claude mcp add-json -s user pairup …` and an
  `mcp.pairup` entry in `~/.config/opencode/opencode.json`, both with a
  24-hour tool timeout (a tour stop waits while you read);
- installs the VS Code extension if `code` is on your PATH.

`pairup install --dry-run` shows what it would do; `pairup install claude` or
`pairup install opencode` does one. Restart the harness afterwards; for
opencode that includes the background service (`opencode service restart`),
which keeps the config of every directory it has already opened. The opencode
entry sets `"codemode": false`; without it opencode hides MCP tools behind its
code-mode `execute` tool and agents don't find them. Needs neovim 0.11+ and
python3 (standard library only).

## Finding the editor

Every neovim and VS Code window with pairup listens on a socket in a shared
directory: `$PAIRUP_SOCKET_DIR`, else `$XDG_RUNTIME_DIR/pairup`, else
`/tmp/pairup-$USER` (or `vim.g.pairup_socket_dir` / the `pairup.socketDir`
setting). When the agent starts a session, `pairup mcp` picks the editor:

1. the editor whose terminal the agent runs in (`PAIRUP_EDITOR`);
2. else the free editor in the same herdr tab (or tmux window) as the agent;
3. else the only free editor open on the project;
4. else none: the agent tells you to run `:Pairup <id>` (VS Code: "pairup:
   Attach a waiting session") in the editor you want.

One session per editor at a time. If the editor closes, the session waits for
`:Pairup <id>` in another one; if the agent's harness exits, the editor says so.

If a session doesn't attach, run `pairup doctor` *from inside your agent* (ask
it to run the command, or to call the pairup `doctor` tool). It reports the
socket directory that process sees, the editors it can reach and its terminal
tab. When the agent's sandbox can't see the editor's directory, set
`PAIRUP_SOCKET_DIR` to a directory both can see: in your shell for neovim, and
in the MCP server's `env`/`environment` in the harness config. Socket paths
must stay under ~100 bytes. Each `pairup mcp` process logs its tool calls to
`mcp-<pid>.log` in the socket directory (`PAIRUP_LOG=0` turns that off).

## Keys

| key | in the panels | what |
|---|---|---|
| `<leader>pp` | `<Space>` | Play or pause. An implementation starts when you first press play. |
| `<leader>pa` | `a` | Pause and chat. Your message reaches the agent at its next step. If it's mid-edit, the edit rolls back, and after you continue it replays instantly up to where it stopped. |
| `<leader>pc` | | Continue (or `<C-c>` in the chat). |
| `<leader>pn` | `n` | Tour: next stop. |
| `<leader>pN` | `N` | Tour: previous stop (local, no agent round trip). |
| `<leader>pi` | | Switch between tour and implement mode; asks what to explain or build. |
| `<leader>ps` | `s` | Finish the current edit instantly. |
| `<leader>pf` | `f` | Fast-forward: each press doubles the typing speed, up to ×16. |
| `<leader>pF` | `F` | Back to normal speed. |
| `<leader>pb` | | The brief the agent works from, with updates relayed since. |
| `<leader>pt` | | Quickfix list of every file read or edited. |
| `<leader>pd` | | The decision log. |
| `<leader>px` | | End the session: the agent stops; the editor is free for the next one. |
| `<leader>p?` | `?` | Show the keys. |

`<leader>` is whatever your `mapleader` is (Neovim's default is `\`). A key is
skipped if your config already maps it. Change keys with
`require('pairup').setup({ keys = { toggle = '<F5>', ... }, panel_keys = {...}, wpm = 100, autostart = nil })`
or `vim.g.pairup_config`. Every key also has a command: `:PairupPlay`,
`:PairupPause`, `:PairupToggle`, `:PairupAsk`, `:PairupContinue`,
`:PairupNext`, `:PairupPrev`, `:PairupTour [question]`, `:PairupImplement
[what]`, `:PairupSkip`, `:PairupFaster`, `:PairupNormalSpeed`, `:PairupSpeed
<wpm>`, `:PairupBrief`, `:PairupTrail`, `:PairupDecisions`, `:PairupEnd`,
`:PairupHelp`, and `:Pairup [id]` to attach a session.

## How it works

```
 your Claude Code / opencode (your config, your sandbox)
   main agent ── start / relay / status ──┐
   pairup subagent ── brief, narrate, plan, read, edit, write, show, say, done ──┤
                                          ▼
                              pairup mcp (stdio; checks file access)
                                          │ unix socket, JSON lines
                                          ▼
                              neovim: panels, typing, chat, next/pause
```

- `share/tools.json` defines the tools; `pairup mcp` serves the list, so it
  works before any editor exists. Editor tools carry the session id; the
  server routes them to the editor holding that session.
- Sessions are small JSON files next to the sockets (brief, relayed updates,
  which editor has it). `relay` appends to the file, so updates survive an
  editor restart.
- In the editor, every call passes a gate: messages from you or the main
  conversation are delivered by turning the call back with the message, a
  paused session holds calls (except narrate/say/done), and your own changes
  are reported.

Decision logs live in `~/.local/state/pairup` (or `$PAIRUP_STATE_DIR`).

## Tests

```sh
nvim --headless -u NONE -l tests/test_diff.lua      # diff engine, randomised
nvim --headless -u NONE -l tests/test_tools.lua     # edit/write/read/interrupt/resume/skip/multi-repo
nvim --headless -u NONE -l tests/test_tracker.lua   # user changes reach the agent
nvim --headless -u NONE -l tests/test_tour.lua      # diagram layout, show/next/back/questions, gate, relay, done, end
python3 tests/test_hub.py                           # pairup mcp <-> real headless neovims: pairing, path checks, edits, interrupts, relay
EDITOR=vscode python3 tests/test_hub.py             # the same against headless VS Code windows
node editors/vscode/test/pure.js                    # VS Code diff engine; diagram layout identical to neovim's
AGENT=opencode MODE=tour tests/e2e.sh               # a real agent (AGENT=claude|opencode, MODE=tour|implement, MODEL=..., EDITOR_UNDER_TEST=nvim|vscode)
```

`tests/e2e.sh` uses project-local agent config and a private socket directory,
so your own setup isn't touched. In implement mode with opencode, it also
sends the main session a design change mid-implementation, which the main
agent must relay.
