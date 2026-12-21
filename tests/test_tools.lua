-- nvim --headless -u NONE -l tests/test_tools.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
local S = require('pairup.state')
local tools = require('pairup.tools')
local typer = require('pairup.typer')
vim.g.pairup_no_listen = true
require('pairup').setup({ keys = {} })

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.system({ 'git', 'init', '-q', dir })
S.cwd, S.session, S.playing, S.wpm = dir, 'test', true, 6000
require('pairup.layout').ensure_tab(dir)

local fails = 0
local function ok(cond, msg)
  if not cond then
    fails = fails + 1
    print('FAIL: ' .. msg)
  end
end

local function call(name, args, timeout)
  local out
  tools.call(name, args, function(text, err) out = { text = text, err = err } end)
  vim.wait(timeout or 10000, function() return out ~= nil end, 10)
  return out or { text = 'TIMEOUT', err = true }
end

local function readfile(p)
  local f = io.open(p)
  local s = f:read('*a')
  f:close()
  return s
end

-- write a new file
local r = call('write', { path = 'src/a.lua', content = 'local M = {}\n\nfunction M.f(a)\n  return a + 1\nend\n\nreturn M\n' })
ok(not r.err, 'write: ' .. r.text)
ok(readfile(dir .. '/src/a.lua') == 'local M = {}\n\nfunction M.f(a)\n  return a + 1\nend\n\nreturn M\n', 'write content')

-- edit
r = call('edit', { path = 'src/a.lua', old_string = '  return a + 1', new_string = '  -- bumped\n  return a + 2' })
ok(not r.err, 'edit: ' .. r.text)
ok(readfile(dir .. '/src/a.lua'):find('  %-%- bumped\n  return a %+ 2\n') ~= nil, 'edit content: ' .. readfile(dir .. '/src/a.lua'))

-- non-unique / missing
r = call('edit', { path = 'src/a.lua', old_string = 'M', new_string = 'X' })
ok(r.err and r.text:find('matches'), 'non-unique rejected: ' .. r.text)
r = call('edit', { path = 'src/a.lua', old_string = 'nope', new_string = 'X' })
ok(r.err and r.text:find('not found'), 'missing rejected')

-- replace_all
r = call('edit', { path = 'src/a.lua', old_string = 'M', new_string = 'Mod', replace_all = true })
ok(not r.err, 'replace_all: ' .. r.text)
ok(not readfile(dir .. '/src/a.lua'):find('M[ .\n]'), 'replace_all content')

-- read
r = call('read', { path = 'src/a.lua', focus_start = 3, focus_end = 5, why = 'test' })
ok(not r.err and r.text:find('^%s+1\tlocal Mod = {}'), 'read: ' .. r.text)

-- off-plan note
call('plan', { items = { { title = 'x', files = { 'src/b.lua' } } } })
r = call('edit', { path = 'src/a.lua', old_string = '-- bumped', new_string = '-- bumped twice' })
ok(r.text:find('not in the plan'), 'off-plan noted: ' .. r.text)

-- interrupt mid-edit rolls back
S.wpm = 60
local before = readfile(dir .. '/src/a.lua')
local out
tools.call('edit', { path = 'src/a.lua', old_string = 'return Mod', new_string = 'return Mod -- with a long trailing comment' },
  function(text, err) out = { text = text, err = err } end)
vim.wait(800, function() return false end, 10)
ok(typer.current ~= nil, 'typing in progress')
require('pairup').user_message('wait, why?')
vim.wait(1000, function() return out ~= nil end, 10)
ok(out and out.text:find('NOT APPLIED') and out.text:find('wait, why%?'), 'interrupt reply: ' .. vim.inspect(out))
local buf = vim.fn.bufnr(dir .. '/src/a.lua')
ok(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') .. '\n' == before, 'rolled back')

-- re-issuing the interrupted edit replays the watched part instantly
S.wpm = 60 -- 5 chars/s
out = nil
local long = 'return Mod -- ' .. string.rep('x', 40)
tools.call('edit', { path = 'src/a.lua', old_string = 'return Mod', new_string = long },
  function(text, err) out = { text = text, err = err } end)
vim.wait(4000, function() return false end, 10) -- ~20 chars typed
require('pairup').user_message('hm?')
vim.wait(1000, function() return out ~= nil end, 10)
local typed_before = tonumber(out.text:match('%((%d+) of'))
ok(typed_before and typed_before >= 10, 'typed some before interrupt: ' .. tostring(typed_before))
out = nil
local t0 = vim.uv.now()
tools.call('edit', { path = 'src/a.lua', old_string = 'return Mod', new_string = long },
  function(text, err) out = { text = text, err = err } end)
vim.wait(1500, function() return typer.current and typer.current.typed >= typed_before end, 10)
ok(vim.uv.now() - t0 < 1000, 'watched part replayed instantly (' .. (vim.uv.now() - t0) .. 'ms)')
typer.skip()
vim.wait(1000, function() return out ~= nil end, 10)
ok(readfile(dir .. '/src/a.lua'):find(long, 1, true), 'resumed edit content')
call('edit', { path = 'src/a.lua', old_string = long, new_string = 'return Mod' })

-- pause holds typing; skip finishes instantly
S.wpm = 60
out = nil
tools.call('edit', { path = 'src/a.lua', old_string = 'return Mod', new_string = 'return Mod -- skipped' },
  function(text, err) out = { text = text, err = err } end)
S.playing = false
vim.wait(500, function() return false end, 10)
ok(out == nil, 'paused edit does not finish')
typer.skip()
vim.wait(500, function() return out ~= nil end, 10)
ok(out and not out.err, 'skip finished')
ok(readfile(dir .. '/src/a.lua'):find('return Mod %-%- skipped\n$'), 'skip content: ' .. readfile(dir .. '/src/a.lua'))

-- two edits issued in parallel are typed one after the other (regression: one never returned)
S.playing = true
S.wpm = 6000
local o1, o2
local P = require('pairup')
P.call('edit', { path = 'src/a.lua', old_string = 'local Mod = {}', new_string = 'local Mod = { v = 1 }' }, function(t, e) o1 = { t, e } end)
P.call('write', { path = 'src/c.lua', content = 'return 3\n' }, function(t, e) o2 = { t, e } end)
vim.wait(5000, function() return o1 ~= nil and o2 ~= nil end, 10)
ok(o1 and not o1[2] and o2 and not o2[2], 'both parallel calls answered: ' .. vim.inspect({ o1, o2 }))
ok(readfile(dir .. '/src/a.lua'):find('v = 1', 1, true) and readfile(dir .. '/src/c.lua') == 'return 3\n', 'both applied')

-- multi-repo: a file in a second repo opens a second tab
local dir2 = vim.fn.tempname()
vim.fn.mkdir(dir2, 'p')
vim.fn.system({ 'git', 'init', '-q', dir2 })
S.playing, S.wpm = true, 6000
r = call('write', { path = dir2 .. '/b.txt', content = 'hello\n' })
ok(not r.err, 'write repo2')
ok(#vim.api.nvim_list_tabpages() == 2, 'two tabs: ' .. #vim.api.nvim_list_tabpages())

print(fails == 0 and 'tools ok' or ('tools FAILED: ' .. fails))
os.exit(fails == 0 and 0 or 1)
