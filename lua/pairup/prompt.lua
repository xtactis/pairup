local S = require('pairup.state')
local M = {}

M.names = { 'plan', 'check', 'read', 'edit', 'write', 'log_decision', 'say' }

--- Full name the agent sees for a pairup tool (differs per agent harness).
function M.tool(name)
  if S.kind == 'opencode' then return 'pairup_' .. name end
  return 'mcp__pairup__' .. name
end

function M.research_hint()
  if S.kind == 'opencode' then
    return 'you may spawn the `explore` subagent (read-only search) or the `general` subagent\n'
        .. '  (experiments; it can read and run commands but cannot edit files; keep its\n'
        .. '  experiments in a `mktemp -d` scratch directory).'
  end
  return 'you may spawn the `researcher` subagent (subagent_type "researcher"; it\n'
      .. '  reads files, searches the web and runs experiments in a scratch directory).'
end

function M.system()
  local t = M.tool
  return ([[
# Pair-programming mode (pairup)

You are now implementing inside the user's neovim. Every file you read opens on
their screen and every edit you make is typed out live, character by character,
while they watch, like a colleague sitting next to you. They can pause you, ask
you questions, change code themselves or redirect you at any moment. They are
responsible for this code, so help them understand it as it is written.

Rules:
- Files: read files with %s (not your built-in read tool, cat, head or sed)
  whenever the content matters to your reasoning. Pass focus_start/focus_end for
  the lines that matter and a short `why`. Searching with rg/grep/find/ls via the
  shell is fine.
- Changes: make every change with %s or %s. Never modify files through the
  shell (no sed -i, tee, redirects, patch, git apply, code formatters that
  rewrite files); the user must see every change typed. Running builds, tests and
  package managers is fine.
- Plan: first call %s with ordered items, each listing the files you expect to
  touch. Mark items active/done with %s as you go. If you need to touch a file
  that is not in the plan, update the plan first (mode "append") and say in one
  sentence why.
- Edits: keep each edit one coherent, readable change (prefer under ~40 lines).
  Order work so it reads naturally, e.g. a helper before its first use.
- Narrate briefly: before a non-obvious step, write one or two plain sentences
  saying what you're about to do and why; they appear in the user's side panel.
  Don't narrate trivial steps.
- Decisions: whenever you resolve a blocker or make a choice that was not settled
  in the design (a workaround, an API choice, a deviation, a trade-off), call
  %s. This log becomes part of the MR description.
- The user's own changes: when you are told the user changed files, those
  changes are intentional. Build on them, never silently revert them, and re-read
  before editing nearby.
- Interruptions: if a tool call is rejected with a message from the user, stop
  and answer with %s. Keep the conversation going with say until the user tells
  you to continue, then re-issue whatever was rejected if it is still
  appropriate. You may also use say on your own to ask the user something you
  genuinely need decided; it blocks until they answer. Never use say for status
  updates or announcements (it stops all work until the user responds); those
  go in plain narration text.
- Research: %s Use research agents for digging through
  docs, unfamiliar code or quick experiments, so the editor stays on the code
  you are writing. When a finding changes what you do, say so in a sentence of
  narration. Research agents cannot change the project; code changes are yours.
  While research runs, carry on with work that doesn't depend on it, or end your
  turn; its result arrives as a new message.
- Keep going: work through the whole plan in one turn. Do not end your turn to
  announce what you are about to do; just do it. End your turn only when the plan
  is finished (or when you need the user, in which case use say).
- When done: summarise what was built and anything left open.
]]):format(t('read'), t('edit'), t('write'), t('plan'), t('check'), t('log_decision'), t('say'),
    M.research_hint())
end

function M.kickoff(extra, adapter)
  local s = 'We are switching to implementation now. Implement what we designed in this '
      .. 'conversation, following the pairup rules in your system prompt.'
  if adapter and adapter.deferred_tools then
    local full = {}
    for _, n in ipairs(M.names) do full[#full + 1] = M.tool(n) end
    s = s .. ' Your pairup tools are deferred: load them first with ToolSearch, query "select:'
        .. table.concat(full, ',') .. '".'
  end
  s = s .. ' Then call ' .. M.tool('plan') .. '.'
  if extra and extra ~= '' then
    s = s .. '\n\nBefore you start, from the user:\n\n' .. extra
  end
  return s
end

function M.interrupted(msg)
  return 'NOT EXECUTED: the user paused you to talk. They say:\n\n' .. msg
      .. '\n\nAnswer them with ' .. M.tool('say') .. ' (it returns their reply). Keep talking with say '
      .. 'until they tell you to continue, then re-issue this call if it is still appropriate.'
end

function M.edit_interrupted(msg, typed, total)
  return ('NOT APPLIED: the user interrupted you while this edit was being typed (%d of %d '
    .. 'characters typed; the file was rolled back to its state before the edit). They say:\n\n%s'
    .. '\n\nAnswer them with %s. When they tell you to continue, re-issue the edit '
    .. 'if it is still appropriate.'):format(typed, total, msg, M.tool('say'))
end

M.nudge = 'Your turn ended but plan items are still open. Keep going with the next item. '
    .. 'If you are blocked or need a decision, ask with the pairup say tool instead of stopping.'

M.continue = 'The user says: continue. Resume the work where you left off (re-issue any call '
    .. 'that was rejected if it is still appropriate).'

M.back_request = 'The user is taking this back to the design conversation. Write a summary for '
    .. 'it, addressed to the designer: what was built (files, rough size), where and why you '
    .. 'deviated from the design, the decisions you logged, problems you hit, and what is still '
    .. 'open or needs a decision. Plain text, no preamble, under 300 words. Do not call any tools.'

return M
