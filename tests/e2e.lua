-- End-to-end driver: a headless editor waiting for a real agent. Run via tests/e2e.sh.
-- Plays the user: presses next, asks one question, answers say, ends at done.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
vim.opt.rtp:prepend(root)
local S = require('pairup.state')
local P = require('pairup')
P.setup({ keys = {}, wpm = 3000, autostart = true })

local mark = vim.env.E2E_MARKS
local function say(...) io.stdout:write(table.concat({ ... }, ' ') .. '\n') end
local function touch(name) local f = io.open(mark .. '/' .. name, 'w'); if f then f:close() end end
local function exists(name) return vim.uv.fs_stat(mark .. '/' .. name) ~= nil end
local function lines(name)
  local b = vim.fn.bufnr(name)
  return b == -1 and {} or vim.api.nvim_buf_get_lines(b, 0, -1, false)
end

touch('editor-ready')
if not vim.wait(300000, function() return S.session ~= nil end, 100) then
  say('no session attached'); os.exit(1)
end
say('attached:', S.session, S.mode, S.title)
local asked, said, edits_seen = false, 0, 0
local relay_base, relay_wait_until -- E2E_EXPECT_RELAY: at done, wait for the relayed design change
local deadline = vim.uv.now() + 900000
while vim.uv.now() < deadline do
  vim.wait(1000, function()
    return S.show_waiter ~= nil or (S.chat_waiter ~= nil) or S.disconnected
  end, 50)
  if vim.tbl_count(S.touched) > edits_seen then
    edits_seen = vim.tbl_count(S.touched)
    say('edited so far:', table.concat(vim.tbl_map(function(p) return vim.fn.fnamemodify(p, ':t') end, vim.tbl_keys(S.touched)), ', '))
    if not exists('first-edit') then touch('first-edit') end
  end
  if S.disconnected then say('agent disconnected'); break end
  if S.show_waiter then
    local st = S.stops[#S.stops]
    say(('stop %d: %s:%d-%d node=%s  %s'):format(#S.stops, vim.fn.fnamemodify(st.path, ':t'), st.s, st.e,
      tostring(st.node), st.title or ''))
    if st.review then say('   review:', require('pairup.tour').review_tag(st.review), vim.inspect(S.review_marks)) end
    say('   ' .. (st.text or ''):gsub('\n', ' '):sub(1, 200))
    if #S.stops == 2 and not asked then
      asked = true
      P.ask()
      P.user_message('Wait, what happens if two processes add a note at the same moment?')
    elseif #S.stops >= 12 then
      say('too many stops; ending'); P.end_session(); break
    else
      P.next()
    end
  elseif S.chat_waiter and S.finished then
    if vim.env.E2E_EXPECT_RELAY == '1' and not relay_base then
      relay_base, relay_wait_until = 0, vim.uv.now() + 300000
      say('done (first time); waiting for the design change from the main session')
    end
    if relay_base and #S.updates <= relay_base and vim.uv.now() < relay_wait_until then
      vim.wait(1000, function() return false end)
    else
      if relay_base then say('relay handled:', tostring(#S.updates > relay_base)) end
      say('done:', table.concat(lines('pairup://chat'), ' '):sub(-400))
      P.end_session()
      break
    end
  elseif S.chat_waiter then
    said = said + 1
    say('agent says: ' .. table.concat(lines('pairup://chat'), ' '):sub(-300))
    P.continue()
  end
end
local log = lines('pairup://activity')
say('stops:', #S.stops, 'say answers:', said, 'relayed updates:', #S.updates)
say('narrations:', #vim.tbl_filter(function(l) return l ~= '' and not l:match('^%S+ ') end, log))
say('diagram:\n' .. table.concat(lines('pairup://diagram'), '\n'))
say('plan panel:\n' .. table.concat(lines('pairup://plan'), '\n'))
say('activity (tail):\n' .. table.concat(vim.list_slice(log, math.max(1, #log - 40)), '\n'))
touch('editor-done')
vim.wait(1500, function() return false end)
os.exit(0)
