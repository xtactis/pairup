-- End-to-end against real Claude Code. Run via tests/e2e.sh.
-- env: PAIRUP_SESSION, PAIRUP_E2E_DIR
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
local S = require('pairup.state')
local typer = require('pairup.typer')
local P = require('pairup')
P.setup({ keys = {}, wpm = 3000 })
S.auto_approve = true

local log = {}
local function say(...) local s = table.concat({ ... }, ' '); print(s); log[#log + 1] = s end

P.start(vim.env.PAIRUP_SESSION)
P.play()

-- 1. wait for the first edit to start typing, then interrupt with a question
local t0 = vim.uv.now()
local saw = vim.wait(240000, function() return typer.current ~= nil or not S.started end, 20) and typer.current ~= nil
say('typing started:', tostring(saw), (vim.uv.now() - t0) .. 'ms')
if saw then
  P.ask()
  P.user_message('Quick question before you go on: what is this edit for? Answer in one sentence.')
  -- 2. the agent should answer via say()
  local answered = vim.wait(120000, function() return S.chat_waiter ~= nil end, 20)
  say('agent answered via say:', tostring(answered))
  P.continue()
end

-- 3. after the first file lands, pause for 70 s (longer than default hook timeouts)
local user_file
if vim.wait(300000, function() return next(S.touched) ~= nil end, 50) then
  P.pause()
  local held = vim.wait(60000, function() return #S.held > 0 end, 50)
  say('tool call held while paused:', tostring(held))
  -- the user edits the file the agent just wrote
  user_file = next(S.touched)
  local b = vim.fn.bufnr(user_file)
  vim.api.nvim_buf_set_lines(b, 0, 0, false, { '# USER-NOTE: written by the human during the pause' })
  vim.api.nvim_buf_call(b, function() vim.cmd('silent write') end)
  local secs = tonumber(vim.env.PAIRUP_E2E_PAUSE or '70')
  vim.wait(secs * 1000, function() return false end, 200)
  say(('resuming after %ds, agent still running: %s'):format(secs, tostring(S.started)))
  P.play()
end

-- 4. wait for the turn to finish
-- settled = idle for 3 s straight (a nudge may start another turn right after one ends)
local idle_since
local done = vim.wait(600000, function()
  if S.busy or not S.started then idle_since = nil; return false end
  idle_since = idle_since or vim.uv.now()
  return vim.uv.now() - idle_since > 3000
end, 50)
say('turn done:', tostring(done))
if user_file then
  local f = io.open(user_file); local txt = f:read('*a'); f:close()
  say('user note survived in', user_file, ':', tostring(txt:find('USER-NOTE', 1, true) ~= nil))
  local act = table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr('pairup://activity'), 0, -1, false), '\n')
  say('agent was told about the user change:', tostring(act:find('told the agent about your changes', 1, true) ~= nil))
end
say('plan items:', #S.plan)
for _, it in ipairs(S.plan) do say('  ', it.id, it.status, it.title) end
say('touched:', vim.inspect(vim.tbl_keys(S.touched)))
say('trail:', #S.trail)
say('tabs:', #vim.api.nvim_list_tabpages(), 'wins in tab1:', #vim.api.nvim_tabpage_list_wins(vim.api.nvim_list_tabpages()[1]))
local chat = vim.fn.bufnr('pairup://chat')
if chat ~= -1 then say('chat:\n' .. table.concat(vim.api.nvim_buf_get_lines(chat, 0, -1, false), '\n')) end
local act = vim.fn.bufnr('pairup://activity')
say('activity:\n' .. table.concat(vim.api.nvim_buf_get_lines(act, 0, -1, false), '\n'))
local plan = vim.fn.bufnr('pairup://plan')
say('plan panel:\n' .. table.concat(vim.api.nvim_buf_get_lines(plan, 0, -1, false), '\n'))
require('pairup.adapters.claude').stop()
vim.wait(2000, function() return false end)
os.exit(0)
