# pairup

Watch an agent implement a design live in your editor, the way you'd watch a
colleague type, and stop it at any point to ask what it's doing. Or have it
walk you through how some code works, one stop at a time, or through a diff
(a branch, an MR, what it just built) with the changes marked in the code.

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

- *"walk me through this branch"* / *"show me what you changed"*: a review, a
  tour of the diff with the changes marked (see [Review mode](#review-mode-a-tour-of-a-diff));
- select code, press `<leader>pa` (neovim, visual mode) or run "pairup: Ask about
  the selection" (VS Code), and type your question about it.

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
  visited boxes get a ✓; zoom with the −/+/Fit buttons or Ctrl+scroll, drag
  to pan, and ⤢ or `Ctrl+Alt+P D` opens it full size in an editor tab that
  follows the tour too). Click a box, or `<CR>` on it in neovim, to go to its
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

## Review mode: a tour of a diff

Ask *"review this branch"*, *"walk me through this MR"* or *"show me what you
changed"* and the `pairup-review` skill starts a tour session whose brief names
a **base ref** (`main`'s merge-base, `HEAD~3`, `HEAD` for uncommitted work).
The subagent studies the diff with git, then walks you through it as a tour,
ordered by the story of the change rather than file order, with the reasoning,
risks and what to test beside each stop. It passes `base` to `show`, and the
editor marks what changed in that file:

- **neovim**: added lines are green (`+` in the sign column), changed lines blue
  (`~`), and the old lines they replaced or that were deleted are shown in place
  as red virtual lines; the stop's own range keeps a `▍` sign so the colours stay
  readable. A file added since the base is all green; a file deleted since can
  still be shown (its old text, all red). Highlight groups: `PairupReviewAdd`,
  `PairupReviewChange`, `PairupReviewDelete`, `PairupReviewSignAdd`,
  `PairupReviewSignChange`, `PairupReviewSignDelete`.
- **VS Code**: the stop opens a diff editor, the old version (from git, through
  a read-only `pairup-base:` document) on the left and the working tree on the
  right, with the stop's range highlighted on the side it refers to (inline or
  side by side follows your `diffEditor.renderSideBySide`). The panel notes say
  `vs main: +12 −3`.

`pairup mcp` does the git work itself (`git show <base>:<path>`, `git diff -U0`)
from inside the harness's sandbox and forwards the old text and the changed
line ranges, so both editors show the same thing and the editor never runs git.
The stops show the working tree, so the branch under review must be checked out.
Review is a tour session, not a third mode: the gates (read-only, next, ask,
diagram, outline) are the tour's.

## Telling you it's your turn

When the session starts waiting for you (a tour stop waiting for next, a `say`
question, `done` waiting for a follow-up) you are notified once per wait; when
the agent should be working but has made no tool call for a while, you are told
that too (not while it waits for you, is paused, or an edit is being typed; the
next call clears it, and it is just a warning: ask the agent, or end the
session).

- **neovim**: `vim.notify` always, and unless the terminal has focus
  (`FocusGained`/`FocusLost`; unknown counts as not focused) a signal out of the
  editor, chosen by `notify`:
  - `'auto'` (default): inside [herdr](https://herdr.dev) (`HERDR_ENV=1`) it runs
    `herdr notification show`, because herdr emulates the terminal in its panes
    and keeps escape sequences to itself; elsewhere it writes an **OSC 9**
    desktop-notification escape to the terminal with `nvim_ui_send()` (Neovim
    0.12; 0.11 falls back to the tty on stderr). Ghostty, kitty, WezTerm and
    iTerm2 turn that into a desktop notification, also over ssh to a remote
    devbox, since the escape travels with the terminal output. Inside tmux it is
    wrapped in a passthrough (`set -g allow-passthrough on`).
  - `'osc'`: the escape always (`notify_osc = 777` for the `notify;title;body`
    flavour that foot and Ghostty also take); `'herdr'`; `'desktop'`:
    `notify-send`, local sessions only (not over ssh); `false`: nothing.
- **VS Code**: an information message with buttons (Next / Ask, Reply, Open chat,
  End session), and the status bar item turns orange. `pairup.notify` turns it off.
- A tour stop only notifies after you have been idle for `notify_after` seconds
  (default 15; setting `pairup.notifyAfter`) so a reader pressing next is not
  pinged at every stop, but at once if you leave the window. Questions, `done` and
  a quiet agent notify immediately.
- `quiet_minutes` (setting `pairup.quietMinutes`, default 10, 0 = off). Tests
  override the thresholds with `PAIRUP_NOTIFY_AFTER` (seconds) and
  `PAIRUP_QUIET_MINUTES`.

## Asking about code you select

Select lines and ask: in neovim press `<leader>pa` in visual mode (what is
selected, even part of a line, is attached) or run `:'<,'>PairupAsk` (whole
lines); in VS Code run `pairup.ask` (`Ctrl+Alt+P A`) with a selection, or use
"Ask pairup about the selection" in the editor context menu. The chat shows
`📎 path:start-end` next to the message box (`<C-x>` in neovim, the ✕ in VS
Code drops it), and the agent receives the path, the line range, the selected
code in a fence and then your words, through the same route as any chat
message (it pauses the agent, interrupts an edit, or queues). Without a session
you get a notice instead.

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
- **Settings**: `pairup.wpm`, `pairup.autostart`, `pairup.socketDir`,
  `pairup.notify`, `pairup.notifyAfter`, `pairup.quietMinutes`.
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

This links `~/.local/bin/pairup`, the neovim package and the `pairup`,
`pairup-tour` and `pairup-review` skills, then runs `pairup install`. That:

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

One session per editor at a time. The editor keeps a copy of the session's view
(outline, stops, diagram, activity, chat) next to the session file: if it closes,
crashes or the VS Code window reloads, starting it again in the same directory
(neovim) or workspace (VS Code) re-attaches the session by itself and puts the
view back, and the stop the agent was waiting on comes back where it was. You
can also take the session to another editor with `:Pairup <id>`. If the agent's
harness exits, the editor says so.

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
| `<leader>pa` | `a` | Pause and chat. Your message reaches the agent at its next step. If it's mid-edit, the edit rolls back, and after you continue it replays instantly up to where it stopped. In visual mode: ask about the selected code. |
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
`require('pairup').setup({ keys = { toggle = '<F5>', ... }, panel_keys = {...}, wpm = 100, autostart = nil, notify = 'auto', notify_after = 15, quiet_minutes = 10 })`
or `vim.g.pairup_config`. Every key also has a command: `:PairupPlay`,
`:PairupPause`, `:PairupToggle`, `:PairupAsk` (with a range: about those lines), `:PairupContinue`,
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
nvim --headless -u NONE -l tests/test_attention.lua # OSC sequences, notify once per wait, idle delay, focus, quiet agent
nvim --headless -u NONE -l tests/test_ask.lua       # visual-mode / range ask: what the agent receives, no-session notice
python3 tests/test_hub.py                           # pairup mcp <-> real headless neovims: pairing, path checks, edits, interrupts, relay,
                                                    # notifications + quiet agent, ask about a selection, review stops (git base, new/deleted files)
EDITOR=vscode python3 tests/test_hub.py             # the same against headless VS Code windows
node editors/vscode/test/pure.js                    # VS Code diff engine; diagram layout identical to neovim's
AGENT=opencode MODE=tour tests/e2e.sh               # a real agent (AGENT=claude|opencode, MODE=tour|implement|review, MODEL=..., EDITOR_UNDER_TEST=nvim|vscode)
```

`tests/e2e.sh` uses project-local agent config and a private socket directory,
so your own setup isn't touched. In implement mode with opencode, it also
sends the main session a design change mid-implementation, which the main
agent must relay.
