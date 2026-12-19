---
name: pairup
description: Hand the current design conversation off to the user's neovim, where a fork of this session implements it live while the user watches (pair programming). Use when, after discussing a design, the user says things like "ok let's implement this", "let's build it", "go implement it", "hand it to the editor", "pairup", "open it in nvim and implement" or runs /pairup. Do not implement anything yourself in this session once this is triggered.
---

# Hand off to pairup

The user wants to watch the implementation happen live in neovim. A fork of
*this* session will do the work there, so it inherits everything discussed
here. Don't write any code in this session.

1. Write a short handoff note as your reply. The fork reads it as the last
   thing before it starts:
   - what will be built, in two or three sentences;
   - the plan: ordered steps, each with the files (repo-relative or absolute)
     it will touch and a rough size;
   - decisions already settled, and anything still open the implementer must
     decide or ask about.
   Keep it tight; the design discussion itself is already in context.

2. Run:

   ```bash
   pairup handoff ${CLAUDE_SESSION_ID}
   ```

   Run it exactly like that, also in opencode, where the variable is empty and
   pairup finds the session itself. If the user named a model for the
   implementation, add `--model <name>` (opencode: `provider/model`).

3. Relay what the command printed: either where neovim opened, or the
   command the user should run in a new terminal window. Then stop. This
   session stays as it is, so the user can come back to the design discussion.
