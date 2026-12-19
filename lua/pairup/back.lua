-- :PairupBack — ask the implementer for a summary and post it into the design
-- session's terminal (herdr pane or tmux pane), then switch there.
local S = require('pairup.state')
local U = require('pairup.util')
local ui = require('pairup.ui')
local prompt = require('pairup.prompt')

local M = {}
local pending = false   -- ask once the current turn ends
local capturing = nil   -- agent text collected for the summary

local function agent() return require('pairup').agent() end

function M.request()
  if not S.started then return ui.notify('the agent has not started yet; nothing to report back') end
  if capturing then return ui.notify('already writing the summary') end
  if S.busy then
    pending = true
    ui.event('↩', 'will ask for a summary when the agent finishes its turn', 'PairupTool')
    return
  end
  M.ask()
end

function M.ask()
  capturing = {}
  ui.event('↩', 'asking the agent for a summary for the design session', 'PairupTitle')
  agent().send_user(prompt.back_request)
end

--- Agent prose passes through here while a summary is being written.
function M.capture(text)
  if capturing then capturing[#capturing + 1] = text end
end

function M.on_turn_end()
  if pending then
    pending = false
    M.ask()
    return true
  end
  if capturing then
    local text = vim.trim(table.concat(capturing, '\n\n'))
    capturing = nil
    M.deliver(text)
    return true
  end
  return false
end

local function run(cmd)
  local r = vim.system(cmd, { text = true }):wait(15000)
  return r.code == 0, r
end

-- Find the herdr pane running the design session.
local function herdr_pane()
  local h = S.handoff or {}
  local ok, r = run({ 'herdr', 'pane', 'list' })
  if ok then
    local okj, d = pcall(vim.json.decode, r.stdout)
    for _, p in ipairs(okj and d.result and d.result.panes or {}) do
      local sess = p.agent_session and p.agent_session.value
      if sess == S.session then return p.pane_id, p.tab_id end
    end
    for _, p in ipairs(okj and d.result and d.result.panes or {}) do
      if p.pane_id == h.herdr_pane then return p.pane_id, p.tab_id end
    end
  end
  return nil
end

M._herdr_pane = herdr_pane -- for tests

function M.deliver(summary)
  if summary == '' then return ui.notify('the agent wrote no summary', vim.log.levels.WARN) end
  local log = require('pairup.tools').decisions_file()
  local msg = ('Back from implementation (pairup fork %s of this session). The implementer reports:\n\n%s\n\n'
    .. 'Decision log: %s'):format(S.fork_id or '?', summary, log)
  local file = vim.fs.dirname(log) .. '/back.md'
  local f = io.open(file, 'w')
  if f then f:write(msg); f:close() end

  local h = S.handoff or {}
  if vim.fn.executable('herdr') == 1 and (vim.env.HERDR_ENV == '1' or h.herdr_pane) then
    local pane, tab = herdr_pane()
    if pane and run({ 'herdr', 'agent', 'prompt', pane, msg }) then
      if tab then run({ 'herdr', 'tab', 'focus', tab }) end
      return ui.event('↩', 'summary sent to the design session (herdr ' .. pane .. ')', 'PairupTitle')
    end
  end
  if h.tmux_pane and vim.fn.executable('tmux') == 1 then
    if run({ 'tmux', 'send-keys', '-t', h.tmux_pane, '-l', msg }) and run({ 'tmux', 'send-keys', '-t', h.tmux_pane, 'Enter' }) then
      run({ 'tmux', 'select-window', '-t', h.tmux_pane })
      run({ 'tmux', 'select-pane', '-t', h.tmux_pane })
      return ui.event('↩', 'summary sent to the design session (tmux ' .. h.tmux_pane .. ')', 'PairupTitle')
    end
  end
  pcall(vim.fn.setreg, '+', msg)
  ui.event('↩', 'could not reach the design session; summary copied to the clipboard and saved to ' .. U.relpath(file),
    'PairupWarn')
end

return M
