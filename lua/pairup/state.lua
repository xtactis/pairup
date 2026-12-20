-- Shared mutable state for one pairup session (one per nvim instance).
local M = {
  session = nil,        -- design session id we fork from
  fork_id = nil,        -- id of the forked implementation session (from init)
  cwd = nil,            -- project dir of the design session
  model = nil,          -- requested model (nil = whatever the session used)
  model_actual = nil,   -- model reported by the agent
  wpm = 100,            -- typing speed
  mult = 1,             -- fast-forward multiplier
  kind = 'claude',      -- which agent: 'claude' | 'opencode'
  mode = 'implement',   -- 'implement' (live typing) | 'tour' (read-only walkthrough)
  handoff = {},         -- the handoff record (design pane, etc.)
  auto_approve = false, -- tests only: approve every permission prompt

  started = false,      -- agent process launched
  busy = false,         -- agent turn in progress
  playing = false,      -- false = paused
  held = {},            -- tool-gate continuations waiting for resume
  inbox = nil,          -- user message waiting to be delivered at the next tool boundary
  chatting = false,     -- chat modal session active (between :PairupAsk and :PairupContinue)
  chat_waiter = nil,    -- say() continuation waiting for the user's reply
  answering = false,    -- the user asked something; while paused, the agent may still look things up
  cost = 0,
  subagents = 0,        -- research agents currently running

  post_notes = {},      -- tool id -> note to attach to that tool's result
  bash_snaps = {},      -- tool id -> disk state before a shell command
  carry_note = nil,     -- note to deliver at the next tool boundary
  plan = {},            -- { {id=, title=, files={}, status=} }
  trail = {},           -- { {path=, kind='read'|'edit', lnum=} }
  touched = {},         -- path -> true (edited files)

  stops = {},           -- tour: { {path, s, e, title, text, node} } in the order shown
  stop_view = nil,      -- tour: index of an earlier stop the user is looking back at
  show_waiter = nil,    -- tour: show() continuation waiting for "next"
  diagram = nil,        -- tour: { spec, render }
  inbox_raw = false,    -- the inbox message is an instruction, not something to answer
}

function M.reset()
  M.started, M.busy, M.playing = false, false, false
  M.held, M.inbox, M.chatting, M.chat_waiter, M.answering = {}, nil, false, nil, false
  M.plan, M.trail, M.touched = {}, {}, {}
  M.post_notes, M.bash_snaps, M.carry_note, M.mult = {}, {}, nil, 1
  M.fork_id, M.cost, M.subagents = nil, 0, 0
  M.stops, M.stop_view, M.show_waiter, M.diagram, M.inbox_raw = {}, nil, nil, nil, false
  M.mode = 'implement'
end

function M.state_dir()
  local d = vim.env.PAIRUP_STATE_DIR or ((vim.env.XDG_STATE_HOME or (vim.env.HOME .. '/.local/state')) .. '/pairup')
  vim.fn.mkdir(d, 'p')
  return d
end

return M
