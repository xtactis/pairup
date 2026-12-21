-- nvim --headless -u NONE -l tests/test_attention.lua
-- Notifications when it is the user's turn, and the quiet-agent warning.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
vim.env.PAIRUP_NOTIFY_AFTER = '0.3'
vim.env.PAIRUP_QUIET_MINUTES = '0.03' -- 1.8 s
vim.env.TMUX = nil
vim.g.pairup_no_listen = true
local S = require('pairup.state')
local P = require('pairup')
local A = require('pairup.attention')
P.setup({ keys = {}, notify = 'osc' })

local fails = 0
local function ok(cond, msg)
  if not cond then
    fails = fails + 1
    print('FAIL: ' .. msg)
  end
end
local notified = {}
vim.notify = function(m) notified[#notified + 1] = m end

-- the escape sequences
ok(A.osc('pairup: your turn', 'stop 2: the parser', 9) == '\27]9;pairup: your turn: stop 2: the parser\7', 'OSC 9: ' .. vim.inspect(A.osc('a', 'b', 9)))
ok(A.osc('t;x', 'b\nc', 777) == '\27]777;notify;t,x;b c\7', 'OSC 777 sanitised: ' .. vim.inspect(A.osc('t;x', 'b\nc', 777)))
vim.env.TMUX = '/tmp/tmux-1/default,1,0'
ok(A.osc('t', 'b', 9) == '\27Ptmux;\27\27]9;t: b\7\27\\', 'tmux passthrough: ' .. vim.inspect(A.osc('t', 'b', 9)))
vim.env.TMUX = nil
ok(#A.osc('x', ('long '):rep(100), 9) < 300, 'long text is cut')

-- a session that is working
S.reset()
S.session, S.started, S.playing, S.mode = 'ts', true, true, 'tour'
A.start_watch()
A.setup()

-- say/done notify at once; a tour stop only after the idle delay
A.waiting('say', 'the agent is asking you: x?')
ok(A.count == 1 and A.sent[1].kind == 'say' and A.sent[1].via[2] == 'osc9', 'say notifies at once, with an OSC: ' .. vim.inspect(A.sent))
ok(notified[1] == 'pairup: the agent is asking you: x?', 'vim.notify too: ' .. tostring(notified[1]))
A.activity(true)
A.waiting('stop', 'stop 1')
ok(A.count == 1, 'a stop does not notify right away')
vim.wait(800, function() return A.count == 2 end, 20)
ok(A.count == 2 and A.sent[2].kind == 'stop', 'a stop notifies once the user has been idle')
-- ... but not when they press next first
A.waiting('stop', 'stop 2')
A.activity(true)
vim.wait(700, function() return false end, 20)
ok(A.count == 2, 'answered stop: no notification')
-- ... and at once when they left the window
A.waiting('stop', 'stop 3')
vim.api.nvim_exec_autocmds('FocusLost', {})
ok(A.count == 3, 'FocusLost fires the pending notification')
-- focused terminal: only vim.notify, no escape
A.activity(true)
vim.api.nvim_exec_autocmds('FocusGained', {})
A.waiting('done', 'the agent is done')
ok(A.count == 4 and #A.sent[4].via == 1, 'focused: just vim.notify: ' .. vim.inspect(A.sent[4]))
A.activity(true)
vim.api.nvim_exec_autocmds('FocusLost', {})

-- configurable
P.config.notify = false
A.waiting('say', 'nobody hears this')
ok(A.count == 4, 'notify = false is silent')
P.config.notify = 'osc'

-- quiet agent: working and no call for 1.8 s
local n = A.count
vim.wait(4000, function() return S.quiet end, 50)
ok(S.quiet, 'agent gone quiet is flagged')
ok(require('pairup.ui').status_line():find('AGENT QUIET', 1, true), 'status line says so: ' .. require('pairup.ui').status_line())
ok(A.count == n + 1 and A.sent[#A.sent].kind == 'quiet', 'one notification')
vim.wait(2500, function() return false end, 50)
ok(A.count == n + 1, 'quiet notifies once')
A.activity(false)
ok(not S.quiet, 'the next call resets it')

-- not quiet while waiting for the user, paused, or typing
S.show_waiter = function() end
vim.wait(2500, function() return S.quiet end, 50)
ok(not S.quiet, 'a stop waiting for the user is not quiet')
S.show_waiter, S.playing = nil, false
A.activity(false)
vim.wait(2500, function() return S.quiet end, 50)
ok(not S.quiet, 'paused is not quiet')
S.playing, S.waiting = true, true
A.activity(false)
vim.wait(2500, function() return S.quiet end, 50)
ok(not S.quiet, 'a call in progress (an edit being typed) is not quiet')
A.stop_watch()

print(fails == 0 and 'attention ok' or ('attention FAILED: ' .. fails))
vim.cmd(fails == 0 and 'qa!' or 'cq!')
