-- nvim --headless -u NONE -l tests/test_tracker.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
vim.g.pairup_no_listen = true
local S = require('pairup.state')
local P = require('pairup')
local tools = require('pairup.tools')
local tracker = require('pairup.tracker')
P.setup({ keys = {} })

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, 'p')
vim.fn.system({ 'git', 'init', '-q', dir })
local function writefile(p, s) local f = io.open(p, 'w'); f:write(s); f:close() end
writefile(dir .. '/a.py', 'def f():\n    return 1\n')
writefile(dir .. '/b.py', 'x = 1\n')
writefile(dir .. '/c.py', 'y = 2\n')

S.reset()
S.session, S.cwd = 'test', dir
require('pairup.layout').ensure_tab(dir)
S.playing, S.wpm = true, 6000
S.started = true

local fails = 0
local function ok(c, m) if not c then fails = fails + 1; print('FAIL: ' .. m) end end
local function call(name, args)
  local out
  tools.call(name, args, function(t, e) out = { text = t, err = e } end)
  vim.wait(10000, function() return out ~= nil end, 10)
  return out
end
-- a call through the gate (P.call), answered synchronously or not at all
local function gate(name, args)
  local d
  P.call(name, args, function(t, e) d = { text = t, err = e } end)
  vim.wait(10000, function() return d ~= nil end, 10)
  return d
end

-- the agent reads and edits a.py: none of that is a "user change"
call('read', { path = 'a.py' })
call('edit', { path = 'a.py', old_string = 'return 1', new_string = 'return 2' })
ok(tracker.collect() == nil, 'agent edits are not reported as user changes')

-- pause; the user edits a.py in the editor (unsaved) and b.py on disk outside nvim
P.pause()
local abuf = vim.fn.bufnr(dir .. '/a.py')
vim.api.nvim_buf_set_lines(abuf, 0, 0, false, { '# user comment' })
vim.wait(50)
writefile(dir .. '/b.py', 'x = 42\n')

-- while paused the next tool call is held
local d
P.call('edit', { path = 'a.py', old_string = 'return 2', new_string = 'return 2' }, function(t, e) d = { text = t, err = e } end)
ok(d == nil and #S.held == 1, 'held while paused')
P.play()
ok(d and d.text:find('NOT executed', 1, true), 'mutating call turned back after user changes, told to re-issue')
ok(d and d.text:find('# user comment', 1, true), 'diff of the editor change included: ' .. tostring(d and d.text))
ok(d and d.text:find('unsaved', 1, true), 'unsaved state mentioned')
ok(d and d.text:find('b.py', 1, true), 'disk change outside nvim mentioned')

-- reported once only
d = gate('check', { id = 'nope', status = 'done' })
ok(d and not d.text:find('user comment', 1, true), 'second call not reported again')

-- non-mutating calls run and carry the note on their result
vim.api.nvim_buf_set_lines(abuf, 0, 1, false, { '# user comment, edited' })
d = gate('read', { path = 'a.py' })
ok(d and d.text:find('1\t# user comment, edited', 1, true), 'read ran: ' .. tostring(d and d.text))
ok(d and d.text:find('made these changes', 1, true) and d.text:find('NOT executed', 1, true) == nil, 'note attached to the read result')

-- the agent's edit continues from the user's version, and isn't reported
local r = call('edit', { path = 'a.py', old_string = 'return 2', new_string = 'return 3' })
ok(not r.err, 'agent edit after user change: ' .. r.text)
ok(tracker.collect() == nil, 'no report after the agent edit')

-- user edits while the chat is open reach the agent with the chat reply
local got
S.chat_waiter = function(msg) got = msg end
vim.api.nvim_buf_set_lines(abuf, 0, 1, false, { '# from the chat' })
P.user_message('looks good')
ok(got and got:find('looks good', 1, true) and got:find('# from the chat', 1, true), 'chat reply carries changes: ' .. tostring(got))

-- a message while the agent is between steps waits for its next call, with the changes
S.inbox = nil
vim.api.nvim_buf_set_lines(abuf, 0, 1, false, { '# change before the question' })
P.user_message('a question')
d = gate('read', { path = 'a.py' })
ok(d and d.text:find('a question', 1, true) and d.text:find('# change before the question', 1, true)
  and d.text:find('NOT EXECUTED', 1, true), 'next call turned back with the message and the change report')

print(fails == 0 and 'tracker ok' or ('tracker FAILED: ' .. fails))
os.exit(fails == 0 and 0 or 1)
