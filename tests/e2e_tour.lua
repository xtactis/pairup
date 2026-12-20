-- End-to-end tour against a real agent. Run via tests/e2e_tour.sh.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
local S = require('pairup.state')
local P = require('pairup')
P.setup({ keys = {} })
S.auto_approve = true

local function say(...) print(table.concat({ ... }, ' ')) end
local function lines(name)
  local b = vim.fn.bufnr(name)
  return b == -1 and {} or vim.api.nvim_buf_get_lines(b, 0, -1, false)
end

P.start(vim.env.PAIRUP_SESSION) -- tours start by themselves
say('mode:', S.mode)
local asked, answered = false, false
local t0 = vim.uv.now()
while true do
  local ev = vim.wait(300000, function()
    return S.show_waiter ~= nil or S.chat_waiter ~= nil or (S.started and not S.busy and vim.uv.now() - t0 > 20000) or not S.started
  end, 50)
  if not ev then say('timeout waiting for the agent'); break end
  if S.show_waiter then
    local st = S.stops[#S.stops]
    say(('stop %d: %s:%d-%d node=%s  %s'):format(#S.stops, vim.fn.fnamemodify(st.path, ':t'), st.s, st.e,
      tostring(st.node), st.title or ''))
    say('   ' .. (st.text or ''):gsub('\n', ' '):sub(1, 220))
    if #S.stops == 2 and not asked then
      asked = true
      P.ask()
      P.user_message('Wait, what happens if two processes add a note at the same moment?')
    elseif #S.stops >= 12 then
      say('too many stops; stopping'); break
    else
      P.next()
    end
  elseif S.chat_waiter then
    answered = answered or asked
    local chat = lines('pairup://chat')
    say('agent says: ' .. table.concat(chat, ' '):sub(-300))
    P.continue()
  else
    -- idle: settle for 5 s to be sure the turn is really over
    if not vim.wait(5000, function() return S.busy or S.show_waiter ~= nil or S.chat_waiter ~= nil end, 50) then break end
  end
  t0 = vim.uv.now()
end
say('stops:', #S.stops, 'question answered via say:', tostring(answered))
say('diagram:\n' .. table.concat(lines('pairup://diagram'), '\n'))
say('plan panel:\n' .. table.concat(lines('pairup://plan'), '\n'))
say('activity (tail):\n' .. table.concat(vim.list_slice(lines('pairup://activity'), math.max(1, #lines('pairup://activity') - 25)), '\n'))
P.agent().stop()
vim.wait(2000, function() return false end)
os.exit(0)
