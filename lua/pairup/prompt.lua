-- Messages the editor sends the agent at runtime. The agent's standing rules
-- live in agents/rules.md (installed as the `pairup` subagent).
local M = {}

function M.tool(name)
  return 'the pairup `' .. name .. '` tool'
end

--- The user switched modes mid-session.
function M.switch(mode, text)
  if mode == 'tour' then
    return 'MODE: tour. The user switched you to tour mode. They want to understand: '
        .. ((text and text ~= '') and text or 'the code you have been working on')
        .. '\nFollow the tour rules: prepare, ' .. M.tool('diagram') .. ', ' .. M.tool('plan')
        .. ' (this replaces the current plan panel), then ' .. M.tool('show') .. ' one stop at a time.'
  end
  return 'MODE: implement. The user switched you to implement mode. '
      .. ((text and text ~= '') and ('They want: ' .. text) or 'Implement the change discussed in the brief.')
      .. '\nFollow the implement rules: call ' .. M.tool('plan') .. ' first (this replaces the tour '
      .. 'outline), then make the changes with ' .. M.tool('edit') .. '/' .. M.tool('write') .. '.'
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

function M.relayed(msg)
  return 'Message from the main conversation (the user\'s design session):\n\n' .. msg
      .. '\n\nTake it into account now: adjust what you are doing, re-plan with ' .. M.tool('plan')
      .. ' if the plan no longer fits, and narrate what changes.'
end

--- The user selected code in the editor and asks about it: path, lines, the code, their words.
function M.selection(sel, text)
  local fence = '```'
  while sel.text:find(fence, 1, true) do fence = fence .. '`' end
  return ('The user selected this code in their editor and says something about it.\n\n'
    .. 'File: %s, lines %d-%d\n%s%s\n%s\n%s\n\nTheir message:\n\n%s'):format(
    sel.rel, sel.s, sel.e, fence, sel.lang or '', sel.text, fence, text)
end

M.continue = 'The user says: continue. Resume the work where you left off (re-issue any call '
    .. 'that was rejected if it is still appropriate).'
M.continue_tour = 'The user says: continue. Resume the tour: show the next stop (or re-show the '
    .. 'stop you were on if your answer took the screen elsewhere).'
M.ended = 'The user ended this pairup session (the normal way a session finishes). Stop now: do not '
    .. 'call any more tools. Your final reply goes back to the main conversation: start it with "Session '
    .. 'ended by the user." and then give your summary (what was built or shown, decisions, anything left open).'

return M
