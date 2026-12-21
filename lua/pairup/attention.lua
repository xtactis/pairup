-- Getting the user's attention: tell them when it is their turn (a tour stop is
-- waiting for next, the agent asked something, the agent is done) and when the
-- agent has gone quiet (no tool call for a while, though it should be working).
--
-- Channels (config `notify`):
--   'auto'    vim.notify, plus the best way out of the editor: `herdr notification
--             show` inside herdr (it swallows OSC sequences from its panes), else
--             an OSC 9 desktop-notification escape written to the terminal Neovim
--             runs in (Ghostty, kitty, WezTerm, iTerm2; works over ssh)
--   'osc'     vim.notify + OSC (see `notify_osc`: 9 or 777)
--   'herdr'   vim.notify + `herdr notification show`
--   'desktop' vim.notify + notify-send (local sessions only: not over ssh)
--   false     nothing at all
-- Escapes and desktop notifications are skipped while Neovim has the terminal's
-- focus (FocusGained/FocusLost; unknown focus counts as unfocused). A tour stop
-- only notifies once the user has been idle for `notify_after` seconds, unless
-- they have left the window; asking, finishing and going quiet notify at once.
local S = require('pairup.state')

local M = {
  focused = nil,   -- nil: unknown; true/false once the terminal reported focus
  count = 0,       -- notifications fired in this session (the test hook reports it)
  sent = {},       -- { {kind=, text=, via={...}} } the last few, for the test hook
}

local uv = vim.uv
local pending       -- { kind, text, timer } a wait that has not been announced yet
local watch         -- repeating timer for the quiet check
local last_activity = uv.hrtime()

local function cfg()
  local ok, P = pcall(require, 'pairup')
  local c = ok and P.config or {}
  local after = tonumber(vim.env.PAIRUP_NOTIFY_AFTER) or c.notify_after or 15
  local quiet = tonumber(vim.env.PAIRUP_QUIET_MINUTES) or c.quiet_minutes or 10
  return {
    notify = c.notify == nil and 'auto' or c.notify,
    osc = c.notify_osc or 9,
    after = after,
    quiet = quiet,
  }
end

-- The escape sequence ------------------------------------------------------------
local function clean(s, n)
  s = tostring(s or ''):gsub('[%c]+', ' '):gsub(';', ',')
  s = vim.trim(s)
  if vim.fn.strchars(s) > n then s = vim.fn.strcharpart(s, 0, n - 1) .. '…' end
  return s
end

--- The desktop-notification escape: OSC 9 (title and body in one string) or OSC 777
--- (`notify;title;body`). Inside tmux it is wrapped in a passthrough (tmux needs
--- `set -g allow-passthrough on`).
function M.osc(title, body, which)
  title, body = clean(title, 60), clean(body, 200)
  local seq
  if which == 777 then
    seq = ('\27]777;notify;%s;%s\7'):format(title, body)
  else
    seq = ('\27]9;%s\7'):format(title .. (body ~= '' and (': ' .. body) or ''))
  end
  if vim.env.TMUX and vim.env.TMUX ~= '' then
    seq = '\27Ptmux;' .. seq:gsub('\27', '\27\27') .. '\27\\'
  end
  return seq
end

local function send_tty(seq)
  if vim.api.nvim_ui_send then -- Neovim 0.12+: written to the TUI's terminal, also over ssh
    return pcall(vim.api.nvim_ui_send, seq)
  end
  -- 0.11: no API for it; stderr is the terminal when Neovim runs in one
  if uv.guess_handle(2) == 'tty' then return pcall(io.stderr.write, io.stderr, seq) end
  return false
end

local function remote()
  return (vim.env.SSH_TTY or vim.env.SSH_CONNECTION or '') ~= ''
end

local function in_herdr()
  return vim.env.HERDR_ENV == '1' and vim.fn.executable('herdr') == 1
end

local function run(cmd)
  pcall(vim.system, cmd, { detach = true, stdout = false, stderr = false })
end

--- Deliver one notification through the configured channels.
local function deliver(kind, title, body)
  local c = cfg()
  local via = {}
  vim.notify('pairup: ' .. body, kind == 'quiet' and vim.log.levels.WARN or vim.log.levels.INFO)
  via[#via + 1] = 'vim.notify'
  if M.focused ~= true then -- the terminal is not in front: reach outside the editor
    local mode = c.notify
    if mode == 'auto' then mode = in_herdr() and 'herdr' or 'osc' end
    if mode == 'herdr' and in_herdr() then
      run({ 'herdr', 'notification', 'show', title, '--body', body, '--sound', 'request' })
      via[#via + 1] = 'herdr'
    elseif mode == 'osc' then
      if send_tty(M.osc(title, body, c.osc)) then via[#via + 1] = 'osc' .. c.osc end
    elseif mode == 'desktop' and not remote() and vim.fn.executable('notify-send') == 1 then
      run({ 'notify-send', '-a', 'pairup', title, body })
      via[#via + 1] = 'notify-send'
    end
  end
  M.count = M.count + 1
  table.insert(M.sent, { kind = kind, text = body, via = via })
  if #M.sent > 20 then table.remove(M.sent, 1) end
end

local function cancel()
  if pending then
    pending.timer:stop()
    pending.timer:close()
    pending = nil
  end
end

local function fire(p)
  if pending ~= p then return end
  cancel()
  if S.ended or not S.session then return end
  deliver(p.kind, p.title, p.text)
end

--- The session now waits for the user. kind: 'stop' | 'say' | 'done'.
function M.waiting(kind, text)
  cancel()
  local c = cfg()
  if c.notify == false then return end
  local delay = (kind == 'stop' and M.focused ~= false) and c.after or 0
  local p = { kind = kind, text = text, title = 'pairup: your turn', timer = uv.new_timer() }
  pending = p
  if delay <= 0 then return fire(p) end
  p.timer:start(delay * 1000, 0, vim.schedule_wrap(function() fire(p) end))
end

-- Quiet agent ------------------------------------------------------------------
function M.minutes_quiet()
  return (uv.hrtime() - last_activity) / 1e9 / 60
end

--- Something happened (a call arrived or was answered, the user pressed play).
function M.activity(answered)
  last_activity = uv.hrtime()
  if answered then cancel() end -- the user answered what was waiting for them
  if S.quiet then
    S.quiet = false
    require('pairup.ui').render()
  end
end

local function working()
  return S.session and not S.ended and S.started and S.playing and not S.disconnected
      and not S.show_waiter and not S.chat_waiter and not S.waiting and #S.held == 0
      and not require('pairup.typer').current
end

local function check()
  local limit = cfg().quiet
  if not limit or limit <= 0 then return end
  if not working() then return end
  local mins = M.minutes_quiet()
  if mins < limit then return end
  local ui = require('pairup.ui')
  if not S.quiet then
    S.quiet = true
    local text = ('the agent has been quiet for %s — it may have stopped without calling done; ask it, or end the session')
        :format(M.fmt(mins))
    ui.event('⚠', text, 'PairupWarn')
    if cfg().notify ~= false then deliver('quiet', 'pairup: agent quiet', text) end
  end
  ui.render()
end

function M.fmt(mins)
  if mins >= 1 then return ('%dm'):format(math.floor(mins + 0.5)) end
  return ('%ds'):format(math.floor(mins * 60 + 0.5))
end

function M.stop_watch()
  if watch then
    watch:stop()
    watch:close()
    watch = nil
  end
  cancel()
end

--- A session was attached: begin counting from now.
function M.start_watch()
  M.stop_watch()
  M.count, M.sent = 0, {}
  last_activity = uv.hrtime()
  local limit = cfg().quiet
  if not limit or limit <= 0 then return end
  local every = math.max(200, math.min(15000, limit * 60 * 1000 / 4))
  watch = uv.new_timer()
  watch:start(every, every, vim.schedule_wrap(check))
end

function M.setup()
  local g = vim.api.nvim_create_augroup('pairup_attention', { clear = true })
  vim.api.nvim_create_autocmd('FocusLost', { group = g, callback = function()
    M.focused = false
    -- they walked away while a stop was waiting: tell them now
    if pending then fire(pending) end
  end })
  vim.api.nvim_create_autocmd('FocusGained', { group = g, callback = function() M.focused = true end })
end

return M
