---
name: pairup
description: Hand the implementation of a design discussed in this conversation to a pairup subagent that types it out live in the user's editor (pair programming), while this conversation stays free. Use when, after discussing a design, the user says things like "ok let's implement this", "let's build it", "go implement it", "hand it to the editor", "pairup", "open it in nvim and implement" or runs /pairup. Do not implement anything yourself once this is triggered.
---

# Hand an implementation to pairup

The `pairup` subagent implements the design in the user's editor while they
watch; every edit is typed out live. Their editor is neovim or VS Code. It knows only what you put in the brief,
so the brief carries this whole conversation's outcome. You stay available to
the user for design questions while it works.

The pairup tools are MCP tools: `start`, `relay`, `status` (Claude Code:
`mcp__pairup__start` etc.; opencode: `pairup_start` etc.). If they are missing,
pairup is not set up: tell the user to run pairup's `install.sh` and restart.

1. Write the brief (markdown). Be complete; the subagent has not seen this
   conversation:
   - the goal, in the user's words;
   - the design as agreed: components, data flow, interfaces, names, and why;
     the alternatives that were rejected and why;
   - the plan: ordered steps, each with the files it touches (repo-relative)
     and a rough size;
   - constraints and preferences the user stated (style, libraries, testing,
     things not to touch);
   - open questions the implementer must decide or ask the user about.

2. Call the pairup `start` tool with `brief`, `mode: "implement"`, a short
   `title` and `project` (the absolute path of the repository).

3. Start the subagent exactly as the result says: in the background, with the
   prompt it gives you. Don't wait for it.

4. Tell the user in two lines: where it opened (or that they need to run
   `:Pairup <id>` in neovim, or "pairup: Attach a waiting session" in VS Code), and that implementation starts when they
   press play there. They can keep talking to you here.

5. While it runs, don't change the code yourself. When the user changes the
   design with you, call the pairup `relay` tool with the session id and what
   changed (and whether the subagent should adjust, re-plan or start over).
   Use `status` when the user asks how it's going. When the subagent finishes,
   tell the user in a few lines what it reported.
