---
name: pairup-review
description: Walk the user through a change (a branch, a merge request, uncommitted work, or what was just built in this conversation) in their editor. A pairup subagent opens the changed code one stop at a time, with what changed marked (added and changed lines highlighted, deleted lines shown in place, or a diff in VS Code), the reasoning, risks and what to test beside each stop, and a diagram of how the changes fit; the user presses next when they're ready, and this conversation stays free. Use when the user asks to review or be walked through a diff, e.g. "review this branch", "walk me through the changes", "walk me through this MR / PR", "show me what you changed", "show me the diff in the editor", "explain what this commit does", or runs /pairup-review. Not for explaining code that did not change (use pairup-tour) and not for making changes (use pairup).
---

# Hand a code review to pairup

The `pairup` subagent studies the diff and walks the user through it in their
editor, one stop at a time, with the changes marked in the code. It knows only
what you put in the brief. Don't explain the change here.

The pairup tools are MCP tools: `start`, `relay`, `status` (Claude Code:
`mcp__pairup__start` etc.; opencode: `pairup_start` etc.). If they are missing,
pairup is not set up: tell the user to run pairup's `install.sh` and restart.

1. Pin down what is compared, with the shell, before you write the brief:
   - **Base ref**: the git ref the change is measured against. A branch or MR:
     `git merge-base <target> HEAD` (the target is usually `main` / `master` or
     what the user names); the last N commits: `HEAD~N`; "what you just built"
     or uncommitted work: `HEAD` (or the commit before your work). Check it
     with `git rev-parse --verify <ref>`.
   - The stops show the **working tree**, so the branch under review must be
     checked out. If it is not the current branch, tell the user and ask before
     switching branches; never switch on your own.
   - Run `git status -sb` and `git diff --stat <base>`; if the diff is empty,
     tell the user there is nothing to review.

2. Write the brief (markdown):
   - what to review and the base ref (the exact ref or hash, and what it means,
     e.g. "branch `feat/tags` against its merge-base with `main`");
   - the intent of the change in the user's words, the MR title or description
     if there is one, and anything you know about why (design decisions made in
     this conversation matter most: the subagent cannot see them);
   - what the user cares about (risk, a part they own, a bug they suspect) and
     what to skip;
   - when it is your own work from this conversation, say so and list the
     decisions and trade-offs.

3. Call the pairup `start` tool with `brief`, `mode: "tour"`, a short `title`
   and `project` (the absolute path of the repository).

4. Start the subagent exactly as the result says: in the background, with the
   prompt it gives you. Don't wait for it.

5. Tell the user in two lines where the review opens (or that they need to run
   `:Pairup <id>` in neovim, or "pairup: Attach a waiting session" in VS Code),
   and that they can keep talking to you here.

6. While it runs: if the user tells you something the reviewer should know, call
   the pairup `relay` tool with the session id. When the subagent finishes,
   tell the user in a line or two what it reported (the risks and what to
   test).
