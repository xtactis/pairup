-- Shared mutable state for the pairup session attached to this editor.
local M = {
  session = nil,        -- pairup session id (from `pairup mcp start`)
  title = '',           -- short name, from the brief
  brief = '',           -- the brief from the main conversation
  updates = {},         -- { {at=, text=} } relayed from the main conversation since
  cwd = nil,            -- project root
  wpm = 100,            -- typing speed
  mult = 1,             -- fast-forward multiplier
  mode = 'implement',   -- 'implement' (live typing) | 'tour' (read-only walkthrough)

  started = false,      -- the user pressed play at least once (tours start by themselves)
  playing = false,      -- false = paused
  links = 0,            -- connections from `pairup mcp` that serve this session
  disconnected = false, -- every connection went away (the harness exited?)
  finished = false,     -- the agent called done and waits for a follow-up
  ended = false,        -- the user ended the session
  held = {},            -- tool-gate continuations waiting for resume
  inbox = nil,          -- message waiting to be delivered at the agent's next step
  inbox_raw = false,    -- the inbox message is an instruction, not something to answer
  chatting = false,     -- chat modal session active (between :PairupAsk and :PairupContinue)
  chat_waiter = nil,    -- say()/done() continuation waiting for the user's reply
  waiting = false,      -- an edit/write/show/say/done call is in progress
  wait_queue = {},      -- such calls issued in parallel, waiting their turn
  answering = false,    -- the user asked something; while paused, the agent may still look things up
  attachment = nil,     -- code selected in the editor, to go with the next chat message
  quiet = false,        -- no tool call for a long while although the agent should be working

  carry_note = nil,     -- note to deliver at the next tool boundary
  plan = {},            -- { {id=, title=, files={}, status=} }
  trail = {},           -- { {path=, kind='read'|'edit', lnum=} }
  touched = {},         -- path -> true (edited files)

  review_marks = nil,   -- tour: { added+changed lines, deleted lines } marked for the current review stop
  review_buf = nil,
  stops = {},           -- tour: { {path, s, e, title, text, node} } in the order shown
  stop_view = nil,      -- tour: index of an earlier stop the user is looking back at
  show_waiter = nil,    -- tour: show() continuation waiting for "next"
  diagram = nil,        -- tour: { spec, render }
}

function M.reset()
  M.session, M.title, M.brief, M.updates = nil, '', '', {}
  M.started, M.playing, M.links, M.disconnected, M.finished, M.ended = false, false, 0, false, false, false
  M.held, M.inbox, M.inbox_raw, M.chatting, M.chat_waiter, M.answering = {}, nil, false, false, nil, false
  M.waiting, M.wait_queue, M.quiet, M.attachment, M.resumed = false, {}, false, nil, false
  M.plan, M.trail, M.touched, M.carry_note, M.mult = {}, {}, {}, nil, 1
  M.stops, M.stop_view, M.show_waiter, M.diagram = {}, nil, nil, nil
  M.review_marks, M.review_buf = nil, nil
  M.mode = 'implement'
end

function M.state_dir()
  local d = vim.env.PAIRUP_STATE_DIR or ((vim.env.XDG_STATE_HOME or (vim.env.HOME .. '/.local/state')) .. '/pairup')
  vim.fn.mkdir(d, 'p')
  return d
end

return M
