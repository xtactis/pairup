-- nvim --headless -u NONE -l tests/test_tracker.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
vim.g.pairup_no_register = true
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
S.session, S.cwd, S.kind = 'test', dir, 'claude'
require('pairup.layout').ensure_tab(dir)
S.playing, S.wpm = true, 6000
S.started = true -- pretend the agent is running
local sent = {}
require('pairup.adapters.claude').send_user = function(t) sent[#sent + 1] = t end

local fails = 0
local function ok(c, m) if not c then fails = fails + 1; print('FAIL: ' .. m) end end
local function call(name, args)
  local out
  tools.call(name, args, function(t, e) out = { text = t, err = e } end)
  vim.wait(10000, function() return out ~= nil end, 10)
  return out
end
local function gate(info)
  local d
  P.handlers.pre_tool(info, function(x) d = x end)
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
P.handlers.pre_tool({ id = 't1', name = 'mcp__pairup__edit', kind = 'mutating' }, function(x) d = x end)
ok(d == nil and #S.held == 1, 'held while paused')
P.play()
ok(d and d.deny, 'mutating call denied after user changes')
ok(d and d.deny:find('# user comment', 1, true), 'diff of the editor change included: ' .. tostring(d and d.deny))
ok(d and d.deny:find('unsaved', 1, true), 'unsaved state mentioned')
ok(d and d.deny:find('b.py', 1, true), 'disk change outside nvim mentioned')
ok(d and d.deny:find('NOT executed', 1, true), 'told to re-issue')

-- reported once only
d = gate({ id = 't2', name = 'mcp__pairup__edit', kind = 'mutating' })
ok(d and d.allow, 'second call allowed (already reported)')

-- non-mutating calls go through and carry the note on their result
vim.api.nvim_buf_set_lines(abuf, 0, 1, false, { '# user comment, edited' })
d = gate({ id = 't3', name = 'mcp__pairup__read', kind = 'other' })
ok(d and d.allow, 'read allowed')
local note = P.handlers.post_tool({ id = 't3', name = 'mcp__pairup__read', kind = 'other' })
ok(note and note:find('edited', 1, true), 'note attached to the read result: ' .. tostring(note))

-- the agent's edit continues from the user's version, and isn't reported
local r = call('edit', { path = 'a.py', old_string = 'return 2', new_string = 'return 3' })
ok(not r.err, 'agent edit after user change: ' .. r.text)
ok(tracker.collect() == nil, 'no report after the agent edit')

-- user edits while the chat is open reach the agent with the chat reply
S.chat_waiter = nil
local got
S.chat_waiter = function(msg) got = msg end
vim.api.nvim_buf_set_lines(abuf, 0, 1, false, { '# from the chat' })
P.user_message('looks good')
ok(got and got:find('looks good', 1, true) and got:find('# from the chat', 1, true), 'chat reply carries changes: ' .. tostring(got))

-- a shell command that writes a tracked file is flagged
vim.fn.system({ 'git', '-C', dir, 'add', '.' })
vim.fn.system({ 'git', '-C', dir, '-c', 'user.email=t@t', '-c', 'user.name=t', 'commit', '-qm', 'x' })
d = gate({ id = 'b1', name = 'Bash', kind = 'mutating', bash = true })
ok(d and d.allow, 'bash allowed')
writefile(dir .. '/c.py', 'y = 3\n')
note = P.handlers.post_tool({ id = 'b1', name = 'Bash', kind = 'mutating', bash = true })
ok(note and note:find('c.py', 1, true), 'bash write flagged: ' .. tostring(note))
ok(S.touched[dir .. '/c.py'] == 'bash', 'marked as touched via shell')

-- build artifacts from a shell command are not flagged
d = gate({ id = 'b2', name = 'Bash', kind = 'mutating', bash = true })
vim.fn.mkdir(dir .. '/__pycache__', 'p')
writefile(dir .. '/__pycache__/a.cpython-314.pyc', 'bytes')
note = P.handlers.post_tool({ id = 'b2', name = 'Bash', kind = 'mutating', bash = true })
ok(note == nil, 'pyc artifacts ignored: ' .. tostring(note))

-- research subagents: held while paused, never handed the user's messages/changes,
-- can't use the pairup edit tools; the implementer's built-in Read is redirected
S.inbox = nil
P.pause()
vim.api.nvim_buf_set_lines(abuf, 0, 1, false, { '# change while research runs' })
local sd
P.handlers.pre_tool({ id = 's1', name = 'Bash', kind = 'mutating', bash = true, subagent = true }, function(x) sd = x end)
ok(sd == nil, 'subagent call held while paused')
S.inbox = 'a question for the implementer'
P.play()
ok(sd and sd.allow, 'subagent call released on play: ' .. vim.inspect(sd))
ok(S.inbox == 'a question for the implementer', 'inbox not consumed by the subagent')
P.handlers.post_tool({ id = 's1', name = 'Bash', bash = true, subagent = true })
d = gate({ id = 's2', name = 'mcp__pairup__edit', kind = 'mutating', subagent = true })
ok(d and d.deny and d.deny:find('cannot change files'), 'subagent pairup edit refused')
d = gate({ id = 'm1', name = 'mcp__pairup__read', kind = 'other' })
ok(d and d.deny and d.deny:find('a question for the implementer', 1, true)
  and d.deny:find('# change while research runs', 1, true), 'implementer gets the message and the change report')
d = gate({ id = 'm2', name = 'Read', kind = 'other', redirect = 'use pairup read' })
ok(d and d.deny == 'use pairup read', 'redirect for built-in Read')

print(fails == 0 and 'tracker ok' or ('tracker FAILED: ' .. fails))
os.exit(fails == 0 and 0 or 1)
