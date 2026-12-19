-- Side panels: plan/status (top) and activity/narration (bottom).
local S = require('pairup.state')
local U = require('pairup.util')
local api = vim.api

local M = {}
local ns = api.nvim_create_namespace('pairup_ui')

local function make_buf(name, ft)
  local existing = vim.fn.bufnr(name)
  if existing ~= -1 then return existing end
  local b = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(b, name)
  vim.bo[b].filetype = ft
  vim.bo[b].bufhidden = 'hide'
  vim.bo[b].modifiable = false
  return b
end

function M.plan_buf() return make_buf('pairup://plan', 'pairup-plan') end
function M.log_buf() return make_buf('pairup://activity', 'pairup-log') end

local function with_modifiable(buf, fn)
  vim.bo[buf].modifiable = true
  local ok, err = pcall(fn)
  vim.bo[buf].modifiable = false
  if not ok then U.log('ui error: ' .. tostring(err)) end
end

-- Append lines to the activity panel. `hl` colours the whole block.
local function append(lines, hl)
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
  -- autoscroll windows that the user isn't currently in
  local last = api.nvim_buf_line_count(buf)
  for _, w in ipairs(vim.fn.win_findbuf(buf)) do
    if w ~= api.nvim_get_current_win() then pcall(api.nvim_win_set_cursor, w, { last, 0 }) end
  end
end

--- Agent prose (its explanation of what it's doing).
function M.narrate(text)
  text = vim.trim(text or '')
  if text == '' then return end
  local lines = U.split_lines(text)
  table.insert(lines, 1, '')
  append(lines, 'PairupAgent')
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
  local st = not S.started and (S.playing and '▶ STARTING' or '⏸ READY — :PairupPlay')
      or S.chat_waiter and '💬 WAITING FOR YOU'
      or (not S.playing) and '⏸ PAUSED'
      or S.busy and '▶ WORKING' or '■ IDLE'
  local model = S.model_actual or S.model or 'default model'
  local cost = S.cost > 0 and ('  $%.2f'):format(S.cost) or ''
  return ('%s  %dwpm  %s%s'):format(st, S.wpm, model, cost)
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
  if #S.plan == 0 then
    add('no plan yet', 'PairupTool')
  else
    local done = 0
    for _, it in ipairs(S.plan) do if it.status == 'done' then done = done + 1 end end
    add(('PLAN  %d/%d'):format(done, #S.plan), 'PairupTitle')
    local icons = { pending = '○', active = '▶', done = '✔', dropped = '✗' }
    for _, it in ipairs(S.plan) do
      local hl = it.status == 'done' and 'PairupTool' or it.status == 'active' and 'PairupActive' or nil
      add(('%s %s. %s'):format(icons[it.status] or '○', it.id, it.title), hl)
      if it.files and #it.files > 0 then add('     ' .. table.concat(it.files, ', '), 'PairupTool') end
    end
  end
  local touched = vim.tbl_keys(S.touched)
  table.sort(touched)
  if #touched > 0 then
    add('')
    add('TOUCHED', 'PairupTitle')
    for _, p in ipairs(touched) do
      local rel = U.relpath(p)
      if in_plan(rel) then add('  ' .. rel) else add('⚠ ' .. rel .. '  (off-plan)', 'PairupWarn') end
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
end

function M.notify(msg, level)
  vim.notify('pairup: ' .. msg, level or vim.log.levels.INFO)
end

return M
