-- The modal chat: a conversation log float with an input float underneath.
local U = require('pairup.util')
local api = vim.api

local M = {}
local ns = api.nvim_create_namespace('pairup_chat')
local log_win, input_win, input_buf
M.on_send = function(_) end
M.on_continue = function() end
M.on_detach = function() end
local attached -- label of the code selection that goes with the next message

local function input_title()
  return attached and (' message · 📎 ' .. attached .. ' ') or ' message '
end

--- Show (or clear, with nil) what is attached to the next message.
function M.set_attachment(label)
  attached = label
  if input_win and api.nvim_win_is_valid(input_win) then
    api.nvim_win_set_config(input_win, { title = input_title(), title_pos = 'left' })
  end
end

local function log_buf()
  local name = 'pairup://chat'
  local b = vim.fn.bufnr(name)
  if b ~= -1 then return b end
  b = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(b, name)
  vim.bo[b].filetype = 'markdown'
  vim.bo[b].bufhidden = 'hide'
  vim.bo[b].modifiable = false
  return b
end

local function valid(w) return w and api.nvim_win_is_valid(w) end

M.log_buf = log_buf

function M.is_open() return valid(log_win) end

function M.append(who, text)
  local b = log_buf()
  local label = ({ you = 'you', agent = 'agent', system = '·' })[who] or who
  local hl = ({ you = 'PairupUser', agent = 'PairupTitle', system = 'PairupTool' })[who]
  local lines = U.split_lines(vim.trim(text))
  vim.bo[b].modifiable = true
  local n = api.nvim_buf_line_count(b)
  local empty = n == 1 and api.nvim_buf_get_lines(b, 0, 1, false)[1] == ''
  local header = (empty and {} or { '' })
  table.insert(header, label .. ':')
  local start = empty and 0 or n
  local hrow = start + #header - 1
  api.nvim_buf_set_lines(b, empty and 0 or -1, -1, false, vim.list_extend(header, lines))
  api.nvim_buf_set_extmark(b, ns, hrow, 0, { end_col = #label + 1, hl_group = hl })
  vim.bo[b].modifiable = false
  if valid(log_win) then
    pcall(api.nvim_win_set_cursor, log_win, { api.nvim_buf_line_count(b), 0 })
  end
end

local function send()
  local lines = api.nvim_buf_get_lines(input_buf, 0, -1, false)
  local text = vim.trim(table.concat(lines, '\n'))
  if text == '' then return end
  api.nvim_buf_set_lines(input_buf, 0, -1, false, { '' })
  M.on_send(text)
end

function M.close()
  for _, w in ipairs({ input_win, log_win }) do
    if valid(w) then api.nvim_win_close(w, true) end
  end
  log_win, input_win = nil, nil
end

function M.open()
  if valid(input_win) then
    api.nvim_set_current_win(input_win)
    vim.cmd('startinsert')
    return
  end
  local cols, rows = vim.o.columns, vim.o.lines
  local w = math.min(110, math.floor(cols * 0.75))
  local h = math.max(12, math.floor(rows * 0.6))
  local ih = 4
  local row = math.floor((rows - h) / 2) - 1
  local col = math.floor((cols - w) / 2)
  local lb = log_buf()
  log_win = api.nvim_open_win(lb, false, {
    relative = 'editor', row = row, col = col, width = w, height = h - ih - 2,
    border = 'rounded', title = ' pairup · agent paused ', title_pos = 'center', style = 'minimal',
  })
  vim.wo[log_win].wrap, vim.wo[log_win].linebreak = true, true
  pcall(api.nvim_win_set_cursor, log_win, { api.nvim_buf_line_count(lb), 0 })
  input_buf = input_buf and api.nvim_buf_is_valid(input_buf) and input_buf or api.nvim_create_buf(false, true)
  vim.bo[input_buf].filetype = 'markdown'
  input_win = api.nvim_open_win(input_buf, true, {
    relative = 'editor', row = row + h - ih, col = col, width = w, height = ih,
    border = 'rounded', title = input_title(), title_pos = 'left',
    footer = ' <CR> send (normal) · <C-s> send · <C-c> continue agent · <C-x> drop attachment · q close, stay paused ',
    footer_pos = 'right', style = 'minimal',
  })
  vim.wo[input_win].wrap = true
  local o = { buffer = input_buf, nowait = true, silent = true }
  vim.keymap.set('n', '<CR>', send, o)
  vim.keymap.set({ 'n', 'i' }, '<C-s>', function() vim.cmd('stopinsert'); send() end, o)
  vim.keymap.set({ 'n', 'i' }, '<C-c>', function() vim.cmd('stopinsert'); M.on_continue() end, o)
  vim.keymap.set({ 'n', 'i' }, '<C-x>', function() M.on_detach() end, o)
  vim.keymap.set('n', 'q', M.close, o)
  vim.keymap.set('n', '<Esc>', M.close, o)
  local lo = { buffer = lb, nowait = true, silent = true }
  vim.keymap.set('n', 'q', M.close, lo)
  vim.keymap.set('n', 'i', function() M.open() end, lo)
  vim.keymap.set('n', '<C-c>', function() M.on_continue() end, lo)
  api.nvim_create_autocmd('WinClosed', {
    pattern = { tostring(input_win), tostring(log_win) },
    once = true,
    callback = function() vim.schedule(M.close) end,
  })
  vim.cmd('startinsert')
end

return M
