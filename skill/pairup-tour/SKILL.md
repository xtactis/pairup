---
name: pairup-tour
description: Give the user a guided tour of code in this repository inside their neovim. A fork of this session opens the relevant files one stop at a time, with the important lines highlighted, an explanation beside each stop and a diagram of how the parts connect; the user presses next when they're ready. Use when the user asks to be shown how something in the codebase works, e.g. "show me how X works", "walk me through the code for X", "give me a tour of X", "how does X work here? show me in the editor", "I need to change X, show me where it lives", or runs /pairup-tour. Not for teaching general concepts unrelated to this codebase.
---

# Hand off a code tour to pairup

The user wants to be walked through code in their editor. A fork of *this*
session gives the tour there: it explores, draws a diagram, and shows one stop
at a time while the user reads at their own pace. Don't explain the code here.

1. Reply with a short note for the guide (the fork reads it as the last thing
   before it starts):
   - what the user wants to understand, in their words;
   - the change they have in mind, if they mentioned one (the tour should end
     where that change would go);
   - anything you already know that saves exploring: entry points, files,
     names. Don't go searching for it now; the guide explores on its own.

2. Run:

   ```bash
   pairup tour ${CLAUDE_SESSION_ID}
   ```

   Run it exactly like that, also in opencode, where the variable is empty and
   pairup finds the session itself. If the user named a model, add
   `--model <name>` (opencode: `provider/model`).

3. Relay what the command printed: either where neovim opened, or the command
   the user should run in a new terminal window. Then stop.
