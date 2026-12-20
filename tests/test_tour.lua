-- nvim --headless -u NONE -l tests/test_tour.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
local S = require('pairup.state')
local tools = require('pairup.tools')
local P = require('pairup')
local Dg = require('pairup.diagram')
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

-- the chat paused the agent; to answer, it may still run commands (regression:
-- a held Bash call deadlocked the chat), but edits wait for play
S.playing = false
local v_bash, v_edit
P.handlers.pre_tool({ id = 'b1', name = 'Bash', kind = 'mutating', bash = true }, function(v) v_bash = v end)
ok(v_bash and v_bash.allow, 'bash runs while answering a question')
S.mode = 'implement'
P.handlers.pre_tool({ id = 'e1', name = 'mcp__pairup__edit', kind = 'mutating' }, function(v) v_edit = v end)
ok(v_edit == nil and #S.held == 1, 'edit held while paused')
S.mode = 'tour'
S.held, S.bash_snaps, S.playing = {}, {}, true
require('pairup.chat').close()

-- the gate refuses edits in tour mode and show in implement mode
local verdict
P.handlers.pre_tool({ id = 'x', name = 'mcp__pairup__edit', kind = 'mutating' }, function(v) verdict = v end)
ok(verdict and verdict.deny and verdict.deny:find('read%-only'), 'edit refused in tour mode')
S.mode = 'implement'
verdict = nil
P.handlers.pre_tool({ id = 'y', name = 'pairup_show', kind = 'other' }, function(v) verdict = v end)
ok(verdict and verdict.deny, 'show refused in implement mode')
S.mode = 'tour'

-- mode switch while a show waits: the instruction goes straight back, without the question hint
local wait3 = call('show', { path = 'src/app.lua', start_line = 1, end_line = 2, explanation = 'x' })
P.switch_mode('implement', 'add a flag')
local r3 = wait3()
ok(S.mode == 'implement', 'mode switched')
ok(r3 and r3.text:find('MODE: implement', 1, true) and not r3.text:find('Answer with say', 1, true), 'switch delivered raw')

if fails == 0 then print('tour ok') else print(fails .. ' failures'); os.exit(1) end
os.exit(0)
