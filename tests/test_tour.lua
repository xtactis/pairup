-- nvim --headless -u NONE -l tests/test_tour.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
local S = require('pairup.state')
local tools = require('pairup.tools')
local P = require('pairup')
local Dg = require('pairup.diagram')
vim.g.pairup_no_listen = true
P.setup({ keys = {} })

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.system({ 'git', 'init', '-q', dir })
local f = io.open(dir .. '/src/app.lua', 'w')
for i = 1, 60 do f:write(('-- line %d\n'):format(i)) end
f:close()
S.cwd, S.session, S.playing, S.started, S.mode = dir, 'test', true, true, 'tour'
require('pairup.layout').ensure_tab(dir)

local fails = 0
local function ok(cond, msg)
  if not cond then
    fails = fails + 1
    print('FAIL: ' .. msg)
  end
end

local function call(name, args)
  local out
  tools.call(name, args, function(text, err) out = { text = text, err = err } end)
  return function(timeout)
    vim.wait(timeout or 2000, function() return out ~= nil end, 10)
    return out
  end
end

local function buf_lines(name)
  return vim.api.nvim_buf_get_lines(vim.fn.bufnr(name), 0, -1, false)
end

-- diagram renderer: every node gets a box, arrows exist, rows are equally wide in cells
local d = assert(Dg.render({
  nodes = { { id = 'a', label = 'entry' }, { id = 'b', label = 'parse', detail = 'src/app.lua' },
    { id = 'c', label = 'store' }, { id = 'e', label = 'error' } },
  edges = { { from = 'a', to = 'b' }, { from = 'b', to = 'c', label = 'ok' }, { from = 'b', to = 'e' },
    { from = 'a', to = 'c' }, { from = 'c', to = 'a', label = 'retry' } },
}))
ok(vim.tbl_count(d.boxes) == 4, 'four boxes')
local text = table.concat(d.lines, '\n')
ok(text:find('▼ ok', 1, true) ~= nil, 'edge label drawn')
ok(text:find('retry', 1, true) ~= nil, 'back edge label drawn')
ok(select(2, text:gsub('▼', '')) >= 4, 'an arrow into every target')
for _, b in pairs(d.boxes) do
  local s = Dg.byte_range(d, b.r, b.c, 1)
  ok(d.lines[b.r + 1]:sub(s + 1, s + 3) == '┌', 'box corner where expected')
end
ok(Dg.node_at(d, d.boxes.b.r + 1, Dg.byte_range(d, d.boxes.b.r + 1, d.boxes.b.c + 2, 1)) == 'b', 'node_at finds box')
ok(not Dg.render({ nodes = { { id = 'x' } }, edges = { { from = 'x', to = 'y' } } }), 'unknown node is an error')

-- diagram tool
local r = call('diagram', {
  title = 'request flow',
  nodes = { { id = 'in', label = 'input' }, { id = 'p', label = 'process' }, { id = 'out', label = 'output' } },
  edges = { { from = 'in', to = 'p' }, { from = 'p', to = 'out' } },
})()
ok(r and not r.err, 'diagram: ' .. (r and r.text or 'nil'))
ok(require('pairup.layout').diagram_win() ~= nil, 'diagram window open')
ok(table.concat(buf_lines('pairup://diagram'), '\n'):find('process', 1, true) ~= nil, 'diagram drawn in buffer')

call('plan', { items = { { id = '1', title = 'input', files = { 'src/app.lua' } }, { id = '2', title = 'output', files = { 'src/app.lua' } } } })()

-- show blocks until next
local wait1 = call('show', { path = 'src/app.lua', start_line = 10, end_line = 20, title = 'reading input',
  explanation = 'This is where **input** arrives.', node = 'in', item = '1' })
ok(wait1(300) == nil, 'show waits for the user')
ok(S.show_waiter ~= nil, 'show waiter set')
ok(table.concat(buf_lines('pairup://notes'), '\n'):find('input** arrives', 1, true) ~= nil, 'notes show the explanation')
ok(vim.api.nvim_buf_get_name(0):match('src/app.lua$') ~= nil, 'code is in the current window')
ok(vim.fn.line('.') == 10, 'cursor at the stop')
ok(S.plan[1].status == 'active', 'outline item active')
ok(require('pairup.ui').status_line():find('YOUR TURN', 1, true) ~= nil, 'status says your turn')
P.next()
local r1 = wait1()
ok(r1 and r1.text:find('pressed next', 1, true), 'next resolves show')

-- second stop; user asks a question instead
local wait2 = call('show', { path = 'src/app.lua', start_line = 40, end_line = 45, explanation = 'Output.', node = 'out', item = '2' })
ok(S.plan[1].status == 'done' and S.plan[2].status == 'active', 'outline advances')
P.prev()
ok(S.stop_view == 1 and vim.fn.line('.') == 10, 'previous stop shown locally')
ok(wait2(200) == nil, 'browsing back does not resolve show')
P.next()
ok(S.stop_view == nil and vim.fn.line('.') == 40, 'next returns to current stop')
P.user_message('why line 42?')
local r2 = wait2()
ok(r2 and r2.text:find('why line 42?', 1, true) and r2.text:find('Answer with say', 1, true), 'question returned to agent')
ok(S.show_waiter == nil and S.chat_waiter == nil, 'waiters cleared')

-- the chat paused the agent; to answer, it may still look at code, but edits wait for play
S.playing = false
local function gate(name, args)
  local out
  P.call(name, args, function(t, e) out = { text = t, err = e } end)
  return out
end
ok(gate('read', { path = 'src/app.lua' }) ~= nil, 'read runs while answering a question')
S.mode = 'implement'
ok(gate('edit', { path = 'src/app.lua', old_string = '-- line 1\n', new_string = '-- one\n' }) == nil and #S.held == 1,
  'edit held while paused')
S.held, S.playing, S.waiting = {}, true, false
require('pairup.chat').close()

-- the gate refuses edits in tour mode and show in implement mode
local v = gate('show', { path = 'src/app.lua', start_line = 1, end_line = 2, explanation = 'x' })
ok(v and v.err and v.text:find('tour mode', 1, true), 'show refused in implement mode')
S.mode = 'tour'
v = gate('edit', { path = 'src/app.lua', old_string = 'a', new_string = 'b' })
ok(v and v.err and v.text:find('read%-only'), 'edit refused in tour mode')

-- mode switch while a show waits: the instruction goes straight back, without the question hint
local wait3 = call('show', { path = 'src/app.lua', start_line = 1, end_line = 2, explanation = 'x' })
P.switch_mode('implement', 'add a flag')
local r3 = wait3()
ok(S.mode == 'implement', 'mode switched')
ok(r3 and r3.text:find('MODE: implement', 1, true) and not r3.text:find('Answer with say', 1, true), 'switch delivered raw')

-- done waits for a follow-up; a relayed design change while it waits goes straight to the agent
S.mode = 'tour'
local wait4 = call('done', { summary = 'the three things' })
ok(wait4(200) == nil and S.finished, 'done waits')
ok(require('pairup.ui').status_line():find('DONE', 1, true), 'status says done')
require('pairup.server').handlers.relay({ session = S.session, message = 'use tags, not labels' }, function() end, { sessions = {} })
local r4 = wait4()
ok(r4 and r4.text:find('use tags, not labels', 1, true) and r4.text:find('main conversation', 1, true), 'relay reaches a finished agent')
ok(not S.finished and #S.updates == 1, 'update recorded')

-- a relay during a stop waits for the agent's next step instead of skipping the stop
local wait5 = call('show', { path = 'src/app.lua', start_line = 5, end_line = 6, explanation = 'y' })
require('pairup.server').handlers.relay({ session = S.session, message = 'second change' }, function() end, { sessions = {} })
ok(wait5(200) == nil, 'stop still waiting after a relay')
P.next()
ok(wait5() ~= nil, 'next still works')
v = gate('plan', { items = {} })
ok(v and v.text:find('second change', 1, true) and v.text:find('NOT executed', 1, true), 'relay delivered at the next step')

-- a stop past the end of the file is refused with the real length
local bad = gate('show', { path = 'src/app.lua', start_line = 70, end_line = 80, explanation = 'x' })
ok(bad and bad.err and bad.text:find('only 60 lines', 1, true), 'out-of-range stop refused: ' .. tostring(bad and bad.text))
ok(not S.waiting, 'refused stop does not block the next one')

-- two stops issued in parallel are shown one after the other (regression: the first never returned)
local outs = {}
P.call('show', { path = 'src/app.lua', start_line = 10, end_line = 11, explanation = 'first' }, function(t) outs[1] = t end)
P.call('show', { path = 'src/app.lua', start_line = 20, end_line = 21, explanation = 'second' }, function(t) outs[2] = t end)
vim.wait(100, function() return false end)
ok(vim.fn.line('.') == 10 and #S.wait_queue == 1, 'first parallel stop on screen, second queued')
P.next()
vim.wait(500, function() return outs[1] ~= nil and vim.fn.line('.') == 20 end, 10)
ok(outs[1] and not outs[2] and vim.fn.line('.') == 20, 'next answers the first and shows the second')
P.next()
vim.wait(500, function() return outs[2] ~= nil end, 10)
ok(outs[2] ~= nil and not S.waiting, 'second answered')

-- ending the session releases a waiting call and refuses further ones
local wait6 = call('done', { summary = 'bye' })
P.end_session()
local r6 = wait6()
ok(r6 and r6.text:find('ended this pairup session', 1, true), 'end releases done')
v = gate('read', { path = 'src/app.lua' })
ok(v and v.text:find('ended', 1, true), 'calls after the end are refused')

if fails == 0 then print('tour ok') else print(fails .. ' failures'); os.exit(1) end
os.exit(0)
