-- nvim --headless -u NONE -l tests/test_ask.lua
-- Select code in the editor and ask about it: visual-mode key, :[range]PairupAsk, the
-- message the agent gets, and what happens without a session.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
vim.g.pairup_no_listen = true
vim.g.mapleader = ' '
vim.cmd('source ' .. root .. '/plugin/pairup.lua')
local S = require('pairup.state')
local P = require('pairup')
P.setup({ notify = false })
vim.notify = function() end

local fails = 0
local function ok(cond, msg)
  if not cond then
    fails = fails + 1
    print('FAIL: ' .. msg)
  end
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
local f = io.open(dir .. '/src/app.py', 'w')
f:write('import os\n\ndef main():\n    x = compute()  # ``` odd\n    return x\n\nmain()\n')
f:close()
vim.cmd('edit ' .. dir .. '/src/app.py')

-- no session: a clear notice, nothing attached
vim.api.nvim_feedkeys(vim.keycode('3GVj<Space>pa'), 'x', false)
ok(S.attachment == nil, 'no session: nothing attached')
ok(require('pairup.ui').last_notice and require('pairup.ui').last_notice:find('no pairup session', 1, true), 'no session: notice: ' .. tostring(require('pairup.ui').last_notice))
vim.cmd('PairupAsk')

S.cwd, S.session, S.playing, S.started, S.mode = dir, 'ask1', true, true, 'tour'
require('pairup.layout').ensure_tab(dir)
vim.cmd('edit ' .. dir .. '/src/app.py')

-- the agent waits in say(); the visual-mode key attaches the selected lines
local reply
S.chat_waiter = function(msg, raw) reply = { msg = msg, raw = raw } end
vim.api.nvim_feedkeys(vim.keycode('3GVj<Space>pa'), 'x', false)
ok(S.attachment and S.attachment.s == 3 and S.attachment.e == 4 and S.attachment.rel == 'src/app.py', 'selection attached: ' .. vim.inspect(S.attachment))
ok(vim.fn.mode() == 'n', 'visual mode left')
ok(not S.playing and S.chatting, 'asking pauses, like a plain ask')
ok(require('pairup.chat').is_open(), 'chat is open')
local wins = vim.api.nvim_tabpage_list_wins(0)
local title = ''
for _, w in ipairs(wins) do
  local c = vim.api.nvim_win_get_config(w)
  if c.relative ~= '' and c.title then title = title .. vim.inspect(c.title) end
end
ok(title and title:find('src/app.py:3-4', 1, true), 'input title shows what is attached: ' .. tostring(title))
P.user_message('why is compute() called here?')
ok(reply ~= nil, 'delivered to the waiting agent')
local m = reply.msg
ok(m:find('src/app.py, lines 3-4', 1, true), 'path and lines in the message: ' .. m)
ok(m:find('def main():\n    x = compute()', 1, true), 'selected code in the message')
ok(m:find('\n````\n', 1, true), 'fence longer than the backticks inside the code: ' .. m)
ok(m:find('why is compute() called here?', 1, true), 'the question in the message')
ok(S.attachment == nil, 'attachment used up')
local chat = table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr('pairup://chat'), 0, -1, false), '\n')
ok(chat:find('📎 src/app.py:3-4', 1, true) and chat:find('why is compute()', 1, true), 'chat shows the attachment: ' .. chat)

-- a partial, characterwise selection sends just what is selected
require('pairup.chat').close()
vim.cmd('edit ' .. dir .. '/src/app.py')
S.playing = true
S.chat_waiter = function(msg, raw) reply = { msg = msg, raw = raw } end
reply = nil
vim.api.nvim_win_set_cursor(0, { 4, 8 })
vim.api.nvim_feedkeys(vim.keycode('vee<Space>pa'), 'x', false)
ok(S.attachment and S.attachment.text == 'compute()', 'characterwise selection: ' .. vim.inspect(S.attachment))
P.user_message('rename this?')
ok(reply and reply.msg:find('lines 4-4', 1, true) and reply.msg:find('compute()', 1, true), 'partial selection sent')

-- :[range]PairupAsk, and dropping the attachment
require('pairup.chat').close()
vim.cmd('edit ' .. dir .. '/src/app.py')
S.playing = true
S.chat_waiter = function(msg, raw) reply = { msg = msg, raw = raw } end
reply = nil
vim.cmd('5,7PairupAsk')
ok(S.attachment and S.attachment.s == 5 and S.attachment.e == 7, ':PairupAsk with a range attaches those lines')
P.detach()
ok(S.attachment == nil, 'attachment dropped')
require('pairup.chat').close()
vim.cmd('edit ' .. dir .. '/src/app.py')
vim.cmd('PairupAsk')
ok(S.attachment == nil, ':PairupAsk without a range attaches nothing')
require('pairup.chat').close()
vim.cmd('edit ' .. dir .. '/src/app.py')

-- while the agent is not waiting, the message queues like any chat message
S.chat_waiter = nil
vim.cmd('1,2PairupAsk')
P.user_message('and this?')
ok(S.inbox and S.inbox:find('src/app.py, lines 1-2', 1, true) and S.inbox:find('and this?', 1, true), 'queued in the inbox: ' .. tostring(S.inbox))

print(fails == 0 and 'ask ok' or ('ask FAILED: ' .. fails))
vim.cmd(fails == 0 and 'qa!' or 'cq!')
