-- Side panels: plan/status (top) and activity/narration (bottom).
local S = require('pairup.state')
local U = require('pairup.util')
local api = vim.api

local M = {}
local ns = api.nvim_create_namespace('pairup_ui')
M.on_panel_created = function(_) end

--- A side-panel buffer (created once); returns buf, created.
function M.panel_buf(name, ft)
  local existing = vim.fn.bufnr(name)
  if existing ~= -1 then return existing, false end
  local b = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(b, name)
  vim.bo[b].filetype = ft
  vim.bo[b].bufhidden = 'hide'
  vim.bo[b].modifiable = false
  M.on_panel_created(b)
  return b, true
end
local function make_buf(name, ft) return (M.panel_buf(name, ft)) end

function M.plan_buf() return make_buf('pairup://plan', 'pairup-plan') end
function M.log_buf() return make_buf('pairup://activity', 'pairup-log') end

local function with_modifiable(buf, fn)
  vim.bo[buf].modifiable = true
  local ok, err = pcall(fn)
  vim.bo[buf].modifiable = false
  if not ok then U.log('ui error: ' .. tostring(err)) end
end

local stream = nil -- { row } while agent text is streaming into the panel

local function scroll_log(buf)
  local last = api.nvim_buf_line_count(buf)
  for _, w in ipairs(vim.fn.win_findbuf(buf)) do
    if w ~= api.nvim_get_current_win() then pcall(api.nvim_win_set_cursor, w, { last, 0 }) end
  end
end

-- Append lines to the activity panel. `hl` colours the whole block.
local function append(lines, hl)
  stream = nil
  local buf = M.log_buf()
  with_modifiable(buf, function()
    local n = api.nvim_buf_line_count(buf)
    local first_empty = n == 1 and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ''
    local start = first_empty and 0 or n
    api.nvim_buf_set_lines(buf, first_empty and 0 or -1, -1, false, lines)
    if hl then
      for i = 0, #lines - 1 do
        local l = lines[i + 1]
        if #l > 0 then
          api.nvim_buf_set_extmark(buf, ns, start + i, 0, { end_col = #l, hl_group = hl })
        end
      end
    end
  end)
  scroll_log(buf)
end

--- Streaming agent text: start a block, then feed it deltas.
function M.stream_start()
  append({ '', '' })
  stream = { row = api.nvim_buf_line_count(M.log_buf()) - 1 }
end

function M.stream_delta(text)
  if not stream then M.stream_start() end
  local buf = M.log_buf()
  with_modifiable(buf, function()
    local last = api.nvim_buf_line_count(buf) - 1
    local line = api.nvim_buf_get_lines(buf, last, last + 1, false)[1] or ''
    api.nvim_buf_set_text(buf, last, #line, last, #line, U.split_lines(text))
  end)
  scroll_log(buf)
end

function M.stream_end() stream = nil end

--- Agent prose (its explanation of what it's doing).
function M.narrate(text, already_streamed)
  text = vim.trim(text or '')
  if text == '' then return end
  if not already_streamed then
    local lines = U.split_lines(text)
    table.insert(lines, 1, '')
    append(lines, 'PairupAgent')
  end
  if S.chatting then require('pairup.chat').append('agent', text) end
end

--- One-line event: tool activity, state changes...
function M.event(icon, text, hl)
  local lines = U.split_lines(text)
  lines[1] = icon .. ' ' .. lines[1]
  for i = 2, #lines do lines[i] = '    ' .. lines[i] end
  append(lines, hl or 'PairupTool')
end

function M.status_line()
  local okp, P = pcall(require, 'pairup')
  local key = okp and P.config and P.config.keys and P.config.keys.toggle
  key = key and key:gsub('<leader>', vim.g.mapleader == ' ' and '␣' or (vim.g.mapleader or '\\')) or ':PairupPlay'
  local tour = S.mode == 'tour'
  local nkey = okp and P.config and P.config.keys and P.config.keys.next
  nkey = nkey and nkey:gsub('<leader>', vim.g.mapleader == ' ' and '␣' or (vim.g.mapleader or '\\')) or ':PairupNext'
  local st = not S.session and '— no session'
      or S.ended and '■ ENDED'
      or S.disconnected and '⚠ AGENT DISCONNECTED'
      or not S.started and (S.playing and '▶ STARTING' or ('⏸ READY — press ' .. key))
      or S.show_waiter and ('📖 YOUR TURN — ' .. nkey .. ' next')
      or S.finished and '✔ DONE — ask a follow-up or end'
      or S.chat_waiter and '💬 WAITING FOR YOU'
      or S.quiet and ('⚠ AGENT QUIET %s — it may have stopped; ask it, or end the session'):format(
        require('pairup.attention').fmt(require('pairup.attention').minutes_quiet()))
      or (not S.playing) and (#S.held > 0 and '⏸ PAUSED (agent waiting)' or '⏸ PAUSED')
      or (tour and '… PREPARING' or '▶ WORKING')
  local speed = tour and 'tour' or S.mult > 1 and ('%dwpm ×%d'):format(S.wpm, S.mult) or ('%dwpm'):format(S.wpm)
  return ('%s  %s  %s'):format(st, speed, S.session and ('#' .. S.session) or '')
end

local function in_plan(rel)
  for _, it in ipairs(S.plan) do
    for _, f in ipairs(it.files or {}) do
      f = f:gsub('^%./', ''):gsub('/$', '')
      local fr = U.relpath(U.abspath(f))
      if rel == fr or vim.startswith(rel, fr .. '/') then return true end
    end
  end
  return #S.plan == 0
end
M.in_plan = in_plan

function M.render()
  local buf = M.plan_buf()
  local lines, hls = {}, {}
  local function add(l, hl)
    lines[#lines + 1] = l
    if hl then hls[#lines] = hl end
  end
  add(M.status_line(), 'PairupTitle')
  add('')
  local tour = S.mode == 'tour'
  if #S.plan == 0 then
    add(tour and 'no outline yet (the agent is exploring)' or 'no plan yet', 'PairupTool')
  else
    local done = 0
    for _, it in ipairs(S.plan) do if it.status == 'done' then done = done + 1 end end
    add(('%s  %d/%d'):format(tour and 'TOUR' or 'PLAN', done, #S.plan), 'PairupTitle')
    local icons = { pending = '○', active = '▶', done = '✔', dropped = '✗' }
    for _, it in ipairs(S.plan) do
      local hl = it.status == 'done' and 'PairupTool' or it.status == 'active' and 'PairupActive' or nil
      add(('%s %s. %s'):format(icons[it.status] or '○', it.id, it.title), hl)
      if it.files and #it.files > 0 and not tour then add('     ' .. table.concat(it.files, ', '), 'PairupTool') end
    end
  end
  local touched = vim.tbl_keys(S.touched)
  table.sort(touched)
  if #touched > 0 then
    add('')
    add('TOUCHED', 'PairupTitle')
    for _, p in ipairs(touched) do
      local rel = U.relpath(p)
      local via = S.touched[p] == 'bash' and '  (via shell!)' or ''
      if via ~= '' then add('⚠ ' .. rel .. via, 'PairupWarn')
      elseif in_plan(rel) then add('  ' .. rel)
      else add('⚠ ' .. rel .. '  (off-plan)', 'PairupWarn') end
    end
  end
  -- key legend
  local ok, P = pcall(require, 'pairup')
  if ok and P.config and P.config.keys then
    local k = P.config.keys
    local leg = {}
    local legend = tour and { { 'next', 'next' }, { 'prev', 'back' }, { 'ask', 'ask' }, { 'mode', 'implement' }, { 'help', 'keys' } }
        or { { 'toggle', '▶/⏸' }, { 'ask', 'chat' }, { 'skip', 'skip' }, { 'faster', '»' }, { 'help', 'keys' } }
    for _, e in ipairs(legend) do
      if k[e[1]] then leg[#leg + 1] = k[e[1]]:gsub('<leader>', vim.g.mapleader == ' ' and '␣' or (vim.g.mapleader or '\\')) .. ' ' .. e[2] end
    end
    if #leg > 0 then
      add('')
      add(table.concat(leg, '  '), 'PairupKey')
    end
  end
  with_modifiable(buf, function()
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for i, hl in pairs(hls) do
      if #lines[i] > 0 then api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = #lines[i], hl_group = hl }) end
    end
  end)
  vim.g.pairup_status = M.status_line()
  pcall(vim.cmd.redrawstatus)
  require('pairup.persist').save_soon()
end

function M.notify(msg, level)
  M.last_notice = msg
  vim.notify('pairup: ' .. msg, level or vim.log.levels.INFO)
end

return M
