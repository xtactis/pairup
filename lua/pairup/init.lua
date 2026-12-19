-- pairup: watch the agent implement, live, in your editor.
local S = require('pairup.state')
local U = require('pairup.util')
local ui = require('pairup.ui')
local chat = require('pairup.chat')
local typer = require('pairup.typer')
local prompt = require('pairup.prompt')
local layout = require('pairup.layout')
local agent = require('pairup.adapters.claude')

local M = {}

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
end

-- Tool gate: every tool call passes through here (PreToolUse hook) -------------
local function pre_tool(input, respond)
  local name = input.tool_name or ''
  if name == 'mcp__pairup__say' or name == 'ToolSearch' then return respond(vim.empty_dict()) end
  local function try()
    if S.inbox then
      local m = S.inbox
      S.inbox = nil
      return respond({ hookSpecificOutput = {
        hookEventName = 'PreToolUse', permissionDecision = 'deny', permissionDecisionReason = prompt.interrupted(m),
      } })
    end
    if not S.playing then
      table.insert(S.held, try)
      ui.render()
      return
    end
    respond(vim.empty_dict())
  end
  try()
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
  if S.inbox then
    local m = S.inbox
    S.inbox = nil
    return agent.send_user(m)
  end
  -- the agent stopped with work left: nudge it, but not forever
  local progress = #S.trail
  if S.playing and plan_open() then
    if progress ~= S.nudge_progress then S.nudges = 0 end
    S.nudge_progress = progress
    if (S.nudges or 0) < 2 then
      S.nudges = (S.nudges or 0) + 1
      ui.event('↻', 'plan not finished; nudging the agent to continue', 'PairupTool')
      return agent.send_user(prompt.nudge)
    end
    ui.event('⚠', 'agent stopped with plan items open; :PairupAsk to talk to it', 'PairupWarn')
  end
end

agent.handlers = { pre_tool = pre_tool, on_turn_end = on_turn_end }

-- Commands -------------------------------------------------------------------
function M.play()
  if not S.session then return ui.notify('no session; run :Pairup first', vim.log.levels.WARN) end
  S.playing = true
  if not S.started then
    if agent.start() then agent.send_user(prompt.kickoff(S.pending_note)) end
    S.pending_note = nil
  end
  ui.event('▶', 'playing', 'PairupTitle')
  flush_held()
  ui.render()
end

function M.pause()
  S.playing = false
  ui.event('⏸', 'paused', 'PairupTitle')
  ui.render()
end

function M.toggle()
  if S.playing then M.pause() else M.play() end
end

function M.ask()
  if not S.session then return ui.notify('no session; run :Pairup first', vim.log.levels.WARN) end
  if S.playing then M.pause() end
  S.chatting = true
  ui.render()
  chat.open()
end

--- A message typed into the chat modal.
function M.user_message(text)
  chat.append('you', text)
  ui.event('»', text, 'PairupUser')
  if S.chat_waiter then
    local w = S.chat_waiter
    S.chat_waiter = nil
    ui.render()
    return w(text)
  end
  if typer.current then
    typer.abort('interrupted', text)
    return
  end
  if not S.started then
    -- not started yet: fold it into the kickoff; the agent will talk before acting
    S.pending_note = (S.pending_note and (S.pending_note .. '\n\n') or '') .. text
    chat.append('system', 'Noted; this goes to the agent with the kickoff when you continue.')
    return
  end
  if #S.held > 0 then
    S.inbox = text
    flush_held()
    return
  end
  if not S.busy then
    agent.send_user(text)
    return
  end
  S.inbox = text
  chat.append('system', 'Queued: delivered at the agent\'s next step.')
end

function M.continue()
  chat.close()
  S.chatting = false
  if S.chat_waiter then
    local w = S.chat_waiter
    S.chat_waiter = nil
    w(nil)
  end
  M.play()
end

function M.skip()
  if not typer.skip() then ui.notify('nothing is being typed') end
end

function M.speed(wpm)
  wpm = tonumber(wpm)
  if not wpm then return ui.notify(('speed: %d wpm'):format(S.wpm)) end
  S.wpm = math.max(10, wpm)
  ui.render()
end

function M.model(name)
  if not name or name == '' then
    return ui.notify('model: ' .. (S.model_actual or S.model or 'session default'))
  end
  S.model = name
  if agent.running() then agent.set_model(name) end
  ui.event('●', 'model → ' .. name, 'PairupTitle')
  S.model_actual = name
  ui.render()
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

function M.stop()
  agent.stop()
end

-- Session start --------------------------------------------------------------
local function handoff_file(id)
  return S.state_dir() .. '/handoffs/' .. id .. '.json'
end

local function latest_handoff()
  local dir = S.state_dir() .. '/handoffs'
  local best, best_t
  for name in vim.fs.dir(dir) do
    local st = vim.uv.fs_stat(dir .. '/' .. name)
    if st and (not best_t or st.mtime.sec > best_t) then best, best_t = name:gsub('%.json$', ''), st.mtime.sec end
  end
  return best
end

function M.start(id)
  if not vim.g.pairup_setup_done then M.setup(vim.g.pairup_config or {}) end
  id = (id and id ~= '') and id or latest_handoff()
  if not id then return ui.notify('no handoff found; say "let\'s implement this" in Claude Code', vim.log.levels.WARN) end
  if S.started then return ui.notify('a pairup session is already running here', vim.log.levels.WARN) end
  local info = {}
  local f = io.open(handoff_file(id), 'r')
  if f then
    info = vim.json.decode(f:read('*a')) or {}
    f:close()
  end
  S.reset()
  layout.reset()
  S.session = id
  S.cwd = info.cwd or vim.fn.getcwd()
  if info.model and info.model ~= '' then S.model = info.model end
  vim.cmd('cd ' .. vim.fn.fnameescape(S.cwd))
  layout.ensure_tab(U.root_of(S.cwd))
  ui.render()
  ui.event('●', ('ready: forking design session %s\nin %s'):format(id, S.cwd), 'PairupTitle')
  ui.event('·', ':PairupPlay to start · :PairupAsk to talk · :PairupPause · :PairupSkip', 'PairupTool')
  vim.api.nvim_create_autocmd('VimLeavePre', { once = true, callback = function() agent.stop() end })
end

-- Setup ----------------------------------------------------------------------
M.config = {
  wpm = 100,
  keys = { toggle = '<leader>pp', ask = '<leader>pa', continue = '<leader>pc', skip = '<leader>ps', trail = '<leader>pt' },
}

function M.setup(opts)
  vim.g.pairup_setup_done = true
  M.config = vim.tbl_deep_extend('force', M.config, opts or {})
  S.wpm = M.config.wpm
  hl_defaults()
  vim.api.nvim_create_autocmd('ColorScheme', { callback = hl_defaults })
  chat.on_send = M.user_message
  chat.on_continue = M.continue
  local maps = {
    toggle = M.toggle, ask = M.ask, continue = M.continue, skip = M.skip, trail = M.trail,
  }
  for k, lhs in pairs(M.config.keys or {}) do
    if lhs and maps[k] and vim.fn.maparg(lhs, 'n') == '' then
      vim.keymap.set('n', lhs, maps[k], { desc = 'pairup ' .. k })
    end
  end
end

return M
