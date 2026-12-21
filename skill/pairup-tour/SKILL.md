---
name: pairup-tour
description: Give the user a guided tour of code in this repository inside their editor. A pairup subagent opens the relevant files one stop at a time, with the important lines highlighted, an explanation beside each stop and a diagram of how the parts connect; the user presses next when they're ready, and this conversation stays free. Use when the user asks to be shown how something in the codebase works, e.g. "show me how X works", "walk me through the code for X", "give me a tour of X", "how does X work here? show me in the editor", "I need to change X, show me where it lives", or runs /pairup-tour. Not for teaching general concepts unrelated to this codebase, and not for walking through a diff or a branch (use pairup-review).
---

# Hand a code tour to pairup

The `pairup` subagent explores the code and walks the user through it in their
editor, one stop at a time, while they read at their own pace. It knows only
what you put in the brief. Don't explain the code here.

The pairup tools are MCP tools: `start`, `relay`, `status` (Claude Code:
`mcp__pairup__start` etc.; opencode: `pairup_start` etc.). If they are missing,
pairup is not set up: tell the user to run pairup's `install.sh` and restart.

1. Write the brief (markdown):
   - what the user wants to understand, in their words;
   - why: the change they have in mind, if they mentioned one (the tour should
     end where that change would go);
   - their background, if it came up (what they already know, what's new);
   - anything you already know that saves exploring: entry points, files,
     names. Don't go searching for it now; the subagent explores on its own.

2. Call the pairup `start` tool with `brief`, `mode: "tour"`, a short `title`
   and `project` (the absolute path of the repository).

3. Start the subagent exactly as the result says: in the background, with the
   prompt it gives you. Don't wait for it.

4. Tell the user in two lines where the tour opens (or that they need to run
   `:Pairup <id>` in neovim, or "pairup: Attach a waiting session" in VS Code), and that they can keep talking to you here.

5. While it runs: if the user tells you something the guide should know, call
   the pairup `relay` tool with the session id. When the subagent finishes,
   tell the user in a line or two what it reported.
