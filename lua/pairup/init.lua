-- pairup: watch the agent implement, live, in your editor.
local S = require('pairup.state')
local U = require('pairup.util')
local ui = require('pairup.ui')
local chat = require('pairup.chat')
local typer = require('pairup.typer')
local prompt = require('pairup.prompt')
local layout = require('pairup.layout')
local tracker = require('pairup.tracker')

local M = {}

local adapters = {
  claude = function() return require('pairup.adapters.claude') end,
  opencode = function() return require('pairup.adapters.opencode') end,
}

--- The adapter for the current session's agent (Claude Code or opencode).
function M.agent()
  return adapters[S.kind or 'claude']()
end

local function hl_defaults()
  local set = function(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  set('PairupTyped', 'DiffAdd')
  set('PairupDelete', 'DiffDelete')
  set('PairupFocus', 'CursorLine')
  set('PairupFocusSign', 'DiagnosticInfo')
  set('PairupWinbar', 'WinBar')
  set('PairupAgent', 'Normal')
  set('PairupTool', 'Comment')
  set('PairupEdit', 'Added')
  set('PairupActive', 'DiagnosticInfo')
  set('PairupDecision', 'Special')
  set('PairupWarn', 'WarningMsg')
  set('PairupTitle', 'Title')
  set('PairupUser', 'String')
  set('PairupKey', 'Special')
  set('PairupDiagramActive', 'IncSearch')
  set('PairupDiagramSeen', 'DiffChange')
end

-- The gate ---------------------------------------------------------------------
-- Every tool call the agent makes passes through pre_tool before it runs.
--   info = { id, name, kind = 'say'|'meta'|'mutating'|'other', bash = bool }
--   respond({ allow = true }) or respond({ deny = 'reason shown to the agent' })
-- Adapters that can attach a note to a tool's result call post_tool afterwards.

local NOT_RUN = '\n\nThis call was NOT executed so you can take this into account first; '
    .. 're-issue it if it is still appropriate.'

local function pairup_tool(name)
  return name and (name:match('^mcp__pairup__(.+)$') or name:match('^pairup_(.+)$'))
end

-- Paused means "don't change things under the user". While the agent is answering
-- their question it may still search, read and run commands (shell commands are
-- snapshotted, so file changes are still reported); edits wait for play.
local function may_run(info)
  return S.playing or (S.answering and (info.kind ~= 'mutating' or info.bash))
end

local function pre_tool(info, respond)
  if info.redirect then return respond({ deny = info.redirect }) end
  local pt = pairup_tool(info.name)
  if S.mode == 'tour' and (pt == 'edit' or pt == 'write') then
    return respond({ deny = 'Tour mode is read-only: you explain, you do not change files. If the '
        .. 'user wants this change made, they will switch you to implement mode.' })
  end
  if S.mode ~= 'tour' and pt == 'show' then
    return respond({ deny = 'show is for tour mode. In implement mode, read with ' .. prompt.tool('read')
        .. ' and narrate.' })
  end
  if info.kind == 'say' or info.kind == 'meta' then return respond({ allow = true }) end
  if info.subagent then
    -- research agents: held while paused like everything else, but they never get
    -- the user's messages or change reports (those are for the implementer)
    if info.kind == 'mutating' and not info.bash then
      return respond({ deny = 'Research agents cannot change files. Report your findings instead; '
          .. 'the implementer makes the changes.' })
    end
    local function try_sub()
      if not may_run(info) then
        table.insert(S.held, try_sub)
        ui.render()
        return
      end
      if info.bash then S.bash_snaps[info.id] = tracker.disk_state() end
      respond({ allow = true })
    end
    return try_sub()
  end
  local function try()
    if S.inbox then
      local m, raw = S.inbox, S.inbox_raw
      S.inbox, S.inbox_raw = nil, false
      if raw then return respond({ deny = tracker.with_changes(m) .. NOT_RUN }) end
      return respond({ deny = tracker.with_changes(prompt.interrupted(m)) })
    end
    if not may_run(info) then
      table.insert(S.held, try)
      ui.render()
      return
    end
    local report = tracker.collect()
    if S.carry_note then
      report = (report and (report .. '\n\n') or '') .. S.carry_note
      S.carry_note = nil
    end
    if report then
      if info.kind == 'mutating' or not M.agent().post_notes then
        return respond({ deny = report .. NOT_RUN })
      end
      S.post_notes[info.id] = report
    end
    if info.bash then S.bash_snaps[info.id] = tracker.disk_state() end
    respond({ allow = true })
  end
  try()
end

--- Called after a tool ran; returns a note for the agent (or nil).
local function post_tool(info)
  local notes = {}
  if S.post_notes[info.id] then
    notes[#notes + 1] = S.post_notes[info.id]
    S.post_notes[info.id] = nil
  end
  local snap = S.bash_snaps[info.id]
  if snap then
    S.bash_snaps[info.id] = nil
    local changed = tracker.disk_diff(snap, tracker.disk_state())
    if #changed > 0 then
      local rels = {}
      for _, p in ipairs(changed) do
        rels[#rels + 1] = U.relpath(p)
        S.touched[p] = 'bash'
        table.insert(S.trail, { path = p, kind = 'bash', lnum = 1 })
        -- pick up the new content in open buffers, and don't report it as the user's
        local b = vim.fn.bufnr(p)
        if b ~= -1 and vim.api.nvim_buf_is_loaded(b) and not vim.bo[b].modified then
          vim.api.nvim_buf_call(b, function() vim.cmd('silent! edit') end)
          tracker.baseline(b)
        end
      end
      ui.event('⚠', 'shell command changed files outside the editor: ' .. table.concat(rels, ', '), 'PairupWarn')
      ui.render()
      notes[#notes + 1] = 'Note from the editor: that command changed files outside the editor ('
          .. table.concat(rels, ', ') .. '), and the user was shown a warning. If these are generated '
          .. 'or build artifacts, just carry on (mention it in one sentence of narration at most; do '
          .. 'not stop to ask). Source code changes must go through the pairup edit/write tools.'
    end
  end
  if #notes == 0 then return nil end
  return table.concat(notes, '\n\n')
end

local function flush_held()
  local held = S.held
  S.held = {}
  for _, f in ipairs(held) do f() end
end

local function plan_open()
  for _, it in ipairs(S.plan) do
    if it.status == 'pending' or it.status == 'active' then return true end
  end
  return false
end

local function on_turn_end()
  S.answering = false
  local back = require('pairup.back')
  if back.on_turn_end() then return end
  if S.inbox then
    local m = S.inbox
    S.inbox, S.inbox_raw = nil, false
    return M.agent().send_user(tracker.with_changes(m))
  end
  if S.mode == 'tour' then
    for _, it in ipairs(S.plan) do if it.status == 'active' then it.status = 'done' end end
    ui.render()
    ui.event('·', 'tour turn over: ask a follow-up (chat), or switch to implement mode', 'PairupTool')
    return
  end
  if (S.subagents or 0) > 0 then
    ui.event('🔎', ('waiting for %d research agent%s'):format(S.subagents, S.subagents == 1 and '' or 's'), 'PairupTool')
    return
  end
  -- the agent stopped with work left: nudge it, but not forever
  local progress = #S.trail
  if S.playing and plan_open() then
    if progress ~= S.nudge_progress then S.nudges = 0 end
    S.nudge_progress = progress
    if (S.nudges or 0) < 2 then
      S.nudges = (S.nudges or 0) + 1
      ui.event('↻', 'plan not finished; nudging the agent to continue', 'PairupTool')
      return M.agent().send_user(tracker.with_changes(prompt.nudge))
    end
    ui.event('⚠', 'agent stopped with plan items open; ask it what\'s up (chat)', 'PairupWarn')
  end
end

M.handlers = { pre_tool = pre_tool, post_tool = post_tool, on_turn_end = on_turn_end }

-- Commands -------------------------------------------------------------------
local function need_session()
  if S.session then return true end
  ui.notify('no session here; say "let\'s implement this" in your agent, or :Pairup', vim.log.levels.WARN)
  return false
end

function M.play()
  if not need_session() then return end
  S.playing = true
  if not S.started then
    local a = M.agent()
    a.handlers = M.handlers
    if a.start() then a.send_user(prompt.kickoff(tracker.with_changes(S.pending_note), a)) end
    S.pending_note = nil
  end
  ui.event('▶', 'playing', 'PairupTitle')
  flush_held()
  ui.render()
end

function M.pause()
  if not need_session() then return end
  S.playing = false
  S.answering = false
  tracker.on_pause()
  ui.event('⏸', 'paused — look around, change things; the agent will be told what you changed', 'PairupTitle')
  ui.render()
end

function M.toggle()
  if S.playing then M.pause() else M.play() end
end

function M.ask()
  if not need_session() then return end
  if S.playing then M.pause() end
  S.chatting = true
  ui.render()
  chat.open()
end

--- A message typed into the chat modal.
function M.user_message(text)
  chat.append('you', text)
  ui.event('»', text, 'PairupUser')
  M.deliver(text)
end

--- Get `text` to the agent by the quickest route. raw = an instruction from the
--- editor (mode switch, diagram pick) rather than something the user said.
function M.deliver(text, raw)
  if not raw then S.answering = true end
  if S.chat_waiter then
    local w = S.chat_waiter
    S.chat_waiter = nil
    ui.render()
    return w(tracker.with_changes(raw and text or ('The user replies:\n\n' .. text)), raw)
  end
  if typer.current then
    -- report the user's other changes before the rollback touches the buffer
    typer.abort('interrupted', tracker.with_changes(text))
    return
  end
  if not S.started then
    -- not started yet: fold it into the kickoff; the agent will talk before acting
    S.pending_note = (S.pending_note and (S.pending_note .. '\n\n') or '') .. text
    chat.append('system', 'Noted; this goes to the agent with the kickoff when you continue.')
    return
  end
  if #S.held > 0 then
    S.inbox, S.inbox_raw = text, raw or false
    flush_held()
    return
  end
  if not S.busy then
    M.agent().send_user(tracker.with_changes(text))
    return
  end
  S.inbox, S.inbox_raw = text, raw or false
  if not raw then chat.append('system', 'Queued: delivered at the agent\'s next step.') end
end

function M.continue()
  chat.close()
  S.chatting = false
  if S.show_waiter then
    -- a tour stop is waiting: continue = next
    M.play()
    return S.show_waiter()
  end
  if S.chat_waiter then
    local w = S.chat_waiter
    S.chat_waiter = nil
    w(tracker.with_changes(S.mode == 'tour' and prompt.continue_tour or prompt.continue))
  end
  M.play()
end

-- Tour -------------------------------------------------------------------------
function M.next()
  if not need_session() then return end
  if not S.started then return M.play() end
  if not S.playing then M.play() end
  require('pairup.tour').next()
end

function M.prev()
  if not need_session() then return end
  require('pairup.tour').prev()
end

--- Switch between implement and tour mode (target nil = the other one).
--- text: what to explain / implement; asked for when nil.
function M.switch_mode(target, text)
  if not need_session() then return end
  target = target or (S.mode == 'tour' and 'implement' or 'tour')
  if text == nil then
    local q = target == 'tour' and 'Tour: what should the agent explain? '
        or 'Implement: what should the agent do? (empty = what you discussed) '
    return vim.ui.input({ prompt = q }, function(answer)
      if answer == nil then return end
      M.switch_mode(target, answer)
    end)
  end
  S.mode = target
  S.stop_view = nil
  local t = layout.current()
  if t then layout.ensure_panels(t) end
  ui.event('⇄', target == 'tour' and ('tour mode' .. (text ~= '' and (': ' .. text) or ''))
    or ('implement mode' .. (text ~= '' and (': ' .. text) or '')), 'PairupTitle')
  ui.render()
  local msg = prompt.switch(target, text)
  if not S.started then
    S.pending_note = (S.pending_note and (S.pending_note .. '\n\n') or '') .. msg
    return M.play()
  end
  S.playing = true
  M.deliver(msg, true)
  flush_held()
  ui.render()
end

function M.skip()
  if not typer.skip() then ui.notify('nothing is being typed') end
end

function M.speed(wpm)
  wpm = tonumber(wpm)
  if not wpm then return ui.notify(('speed: %d wpm ×%d'):format(S.wpm, S.mult)) end
  S.wpm, S.mult = math.max(10, wpm), 1
  ui.render()
end

--- Fast-forward: each press doubles the typing speed (up to ×16).
function M.faster()
  S.mult = S.mult >= 16 and 16 or S.mult * 2
  ui.render()
  vim.api.nvim_echo({ { ('pairup: ×%d  (%d wpm)'):format(S.mult, S.wpm * S.mult) } }, false, {})
end

function M.normal_speed()
  S.mult = 1
  ui.render()
  vim.api.nvim_echo({ { ('pairup: ×1  (%d wpm)'):format(S.wpm) } }, false, {})
end

local function set_model(name)
  S.model = name
  local a = M.agent()
  if a.running() then a.set_model(name) end
  ui.event('●', 'model → ' .. name, 'PairupTitle')
  S.model_actual = name
  ui.render()
end

function M.model(name)
  if name and name ~= '' then return set_model(name) end
  M.agent().list_models(function(models)
    vim.ui.select(models, { prompt = 'pairup model (now: ' .. (S.model_actual or S.model or 'default') .. ')' },
      function(choice) if choice then set_model(choice) end end)
  end)
end

function M.trail()
  local items, seen = {}, {}
  for i = #S.trail, 1, -1 do
    local t = S.trail[i]
    local key = t.path .. t.kind
    if not seen[key] then
      seen[key] = true
      table.insert(items, 1, { filename = t.path, lnum = t.lnum, text = t.kind })
    end
  end
  vim.fn.setqflist({}, ' ', { title = 'pairup trail', items = items })
  vim.cmd('copen')
end

function M.decisions()
  vim.cmd('split ' .. vim.fn.fnameescape(require('pairup.tools').decisions_file()))
end

function M.back()
  if not need_session() then return end
  require('pairup.back').request()
end

function M.stop()
  if S.session then M.agent().stop() end
end

function M.help()
  local lines = { 'pairup keys' .. (S.session and '' or '  (no session in this nvim)'), '' }
  for _, k in ipairs(M.key_order) do
    local lhs = M.config.keys[k]
    if lhs then lines[#lines + 1] = ('  %-12s %s'):format(lhs, M.key_desc[k]) end
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = '  in the panels: <Space> play/pause, a ask, s skip, f faster, F 1×, n/N next/previous stop, ? help'
  lines[#lines + 1] = '  in the diagram: <CR> on a box revisits its stop (or asks the agent to show it)'
  vim.api.nvim_echo({ { table.concat(lines, '\n') } }, false, {})
end

-- Session start --------------------------------------------------------------
local function handoff_file(id)
  return S.state_dir() .. '/handoffs/' .. id .. '.json'
end

local function latest_handoff()
  local dir = S.state_dir() .. '/handoffs'
  local best, best_t
  if not vim.uv.fs_stat(dir) then return nil end
  for name in vim.fs.dir(dir) do
    local st = vim.uv.fs_stat(dir .. '/' .. name)
    if st and (not best_t or st.mtime.sec > best_t) then best, best_t = name:gsub('%.json$', ''), st.mtime.sec end
  end
  return best
end

function M.start(id)
  if not vim.g.pairup_setup_done then M.setup(vim.g.pairup_config or {}) end
  id = (id and id ~= '') and id or latest_handoff()
  if not id then return ui.notify('no handoff found; say "let\'s implement this" in your agent', vim.log.levels.WARN) end
  if S.started then return ui.notify('a pairup session is already running in this nvim', vim.log.levels.WARN) end
  local info = {}
  local f = io.open(handoff_file(id), 'r')
  if f then
    info = vim.json.decode(f:read('*a')) or {}
    f:close()
  end
  S.reset()
  layout.reset()
  S.session = id
  S.handoff = info
  S.kind = info.agent or 'claude'
  S.mode = info.mode == 'tour' and 'tour' or 'implement'
  S.cwd = info.cwd or vim.fn.getcwd()
  if info.model and info.model ~= vim.NIL and info.model ~= '' then S.model = info.model end
  layout.ensure_tab(U.root_of(S.cwd))
  tracker.on_pause()
  require('pairup.instance').update({ busy = true })
  ui.render()
  ui.event('●', ('ready: forking %s session %s for %s\nin %s'):format(S.kind, id,
    S.mode == 'tour' and 'a tour' or 'implementation', S.cwd), 'PairupTitle')
  if S.mode == 'tour' then
    ui.event('·', ('%s next stop · %s previous · %s ask · %s for all keys'):format(
      M.config.keys.next or ':PairupNext', M.config.keys.prev or ':PairupPrev', M.config.keys.ask or ':PairupAsk',
      M.config.keys.help or ':PairupHelp'), 'PairupTool')
  else
    ui.event('·', ('%s to start · %s to talk · %s for all keys'):format(
      M.config.keys.toggle or ':PairupPlay', M.config.keys.ask or ':PairupAsk', M.config.keys.help or ':PairupHelp'),
      'PairupTool')
  end
  vim.api.nvim_create_autocmd('VimLeavePre', { once = true, callback = function() M.stop() end })
  -- a tour is read-only, so it starts preparing right away
  if info.autostart or (S.mode == 'tour' and info.autostart == nil) then vim.schedule(M.play) end
end

-- Setup ----------------------------------------------------------------------
M.key_order = { 'toggle', 'ask', 'continue', 'next', 'prev', 'mode', 'skip', 'faster', 'normal', 'model', 'trail', 'decisions', 'back', 'stop', 'help' }
M.key_desc = {
  toggle = 'play / pause', ask = 'pause & chat with the agent', continue = 'close chat & continue',
  next = 'tour: next stop', prev = 'tour: previous stop', mode = 'switch tour ⇄ implement mode',
  skip = 'finish the current edit instantly', faster = 'fast-forward: double typing speed',
  normal = 'normal typing speed', model = 'pick model', trail = 'files read/edited (quickfix)',
  decisions = 'decision log', back = 'send summary back to the design session', stop = 'kill the agent',
  help = 'show these keys',
}
M.config = {
  wpm = 100,
  keys = {
    toggle = '<leader>pp', ask = '<leader>pa', continue = '<leader>pc', skip = '<leader>ps',
    next = '<leader>pn', prev = '<leader>pN', mode = '<leader>pi',
    faster = '<leader>pf', normal = '<leader>pF', model = '<leader>pm', trail = '<leader>pt',
    decisions = '<leader>pd', back = '<leader>pb', stop = '<leader>px', help = '<leader>p?',
  },
  -- single keys inside the plan/activity panels
  panel_keys = { toggle = '<Space>', ask = 'a', skip = 's', faster = 'f', normal = 'F', help = '?', next = 'n', prev = 'N' },
}

local function actions()
  return {
    toggle = M.toggle, ask = M.ask, continue = M.continue, skip = M.skip, faster = M.faster,
    next = M.next, prev = M.prev, mode = function() M.switch_mode() end,
    normal = M.normal_speed, model = function() M.model() end, trail = M.trail, decisions = M.decisions,
    back = M.back, stop = M.stop, help = M.help,
  }
end

function M.panel_keymaps(buf)
  local acts = actions()
  for k, lhs in pairs(M.config.panel_keys or {}) do
    if lhs and acts[k] then
      vim.keymap.set('n', lhs, acts[k], { buffer = buf, nowait = true, silent = true, desc = 'pairup ' .. k })
    end
  end
end

function M.setup(opts)
  vim.g.pairup_setup_done = true
  M.config = vim.tbl_deep_extend('force', M.config, opts or {})
  S.wpm = M.config.wpm
  hl_defaults()
  vim.api.nvim_create_autocmd('ColorScheme', { callback = hl_defaults })
  chat.on_send = M.user_message
  chat.on_continue = M.continue
  tracker.setup()
  if M.config.ignore_changes then vim.list_extend(tracker.ignore, M.config.ignore_changes) end
  ui.on_panel_created = M.panel_keymaps
  local acts = actions()
  for k, lhs in pairs(M.config.keys or {}) do
    if lhs and acts[k] then
      local existing = vim.fn.maparg(lhs, 'n', false, true)
      if vim.tbl_isempty(existing) or (existing.desc or ''):match('^pairup') then
        vim.keymap.set('n', lhs, acts[k], { desc = 'pairup ' .. M.key_desc[k] })
      else
        M.config.keys[k] = nil -- taken by the user's config: leave it alone
      end
    end
  end
  require('pairup.instance').register()
end

return M
