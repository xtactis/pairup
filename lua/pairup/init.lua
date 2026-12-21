-- pairup: an agent works in your editor while you watch (implement or tour).
-- The agent runs in your own Claude Code / opencode; `pairup mcp` (started by
-- that harness) connects to this editor and forwards the agent's tool calls.
local S = require('pairup.state')
local U = require('pairup.util')
local ui = require('pairup.ui')
local chat = require('pairup.chat')
local typer = require('pairup.typer')
local prompt = require('pairup.prompt')
local layout = require('pairup.layout')
local tracker = require('pairup.tracker')
local server = require('pairup.server')
local persist = require('pairup.persist')
local attention = require('pairup.attention')

local M = {}

local function hl_defaults()
  local set = function(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  set('PairupTyped', 'DiffAdd')
  set('PairupDelete', 'DiffDelete')
  set('PairupFocus', 'CursorLine')
  set('PairupFocusSign', 'DiagnosticInfo')
  set('PairupWinbar', 'WinBar')
  set('PairupAgent', 'Normal')
  set('PairupTool', 'Comment')
  set('PairupEdit', 'Added')
  set('PairupActive', 'DiagnosticInfo')
  set('PairupDecision', 'Special')
  set('PairupWarn', 'WarningMsg')
  set('PairupTitle', 'Title')
  set('PairupUser', 'String')
  set('PairupKey', 'Special')
  set('PairupReviewAdd', 'DiffAdd')            -- review stops: new lines
  set('PairupReviewChange', 'DiffChange')      -- changed lines
  set('PairupReviewDelete', 'DiffDelete')      -- lines that are gone, shown in place
  set('PairupReviewSignAdd', 'Added')
  set('PairupReviewSignChange', 'Changed')
  set('PairupReviewSignDelete', 'Removed')
  set('PairupDiagramActive', 'PmenuSel')       -- the current stop's box, filled
  set('PairupDiagramActiveDetail', 'PmenuSel')
  set('PairupDiagramSeen', 'DiagnosticOk')      -- border of boxes already visited
  set('PairupDiagramBorder', 'Identifier')
  set('PairupDiagramDetail', 'Comment')
  set('PairupDiagramEdge', 'Comment')
  set('PairupDiagramArrow', 'Special')
  set('PairupDiagramEdgeLabel', 'Comment')
  vim.api.nvim_set_hl(0, 'PairupDiagramLabel', { bold = true, default = true })
end

-- The gate ---------------------------------------------------------------------
-- Every editor tool call from the agent passes through here: messages from the
-- user (or the main conversation) are delivered by turning the call back, a
-- paused session holds the call, and the user's own changes are reported.

local NOT_RUN = '\n\nThis call was NOT executed so you can take this into account first; '
    .. 're-issue it if it is still appropriate.'

local FREE = { narrate = true, say = true, done = true, log_decision = true } -- never held
local MUTATING = { edit = true, write = true }

-- Paused means "don't change things under the user". While the agent is answering
-- their question it may still look at code; edits wait for play.
local function may_run(name)
  return S.playing or FREE[name] or (S.answering and not MUTATING[name])
end

local function flush_held()
  local held = S.held
  S.held = {}
  for _, f in ipairs(held) do f() end
end

-- These take over the screen (typing, a stop, the chat): one at a time. Models
-- sometimes issue several in parallel; they then run one after the other.
local SERIAL = { edit = true, write = true, show = true, say = true, done = true }

--- Run one editor tool call from the agent. reply(text, is_error).
function M.call(name, args, reply)
  if S.ended then return reply(prompt.ended) end
  attention.activity(false) -- a call arrived: the agent is not quiet
  do
    local answer = reply
    reply = function(text, err)
      attention.activity(SERIAL[name]) -- answered: the agent gets to think now
      answer(text, err)
    end
  end
  if SERIAL[name] then
    if S.waiting then
      table.insert(S.wait_queue, function() M.call(name, args, reply) end)
      return
    end
    S.waiting = true
    local inner = reply
    reply = function(text, err)
      S.waiting = false
      inner(text, err)
      local nxt = table.remove(S.wait_queue, 1)
      if nxt then vim.schedule(nxt) end
    end
  end
  if S.mode == 'tour' and MUTATING[name] then
    return reply('Tour mode is read-only: you explain, you do not change files. If the user wants this '
      .. 'change made, they will switch you to implement mode.', true)
  end
  if S.mode ~= 'tour' and name == 'show' then
    return reply('show is for tour mode. In implement mode, read with ' .. prompt.tool('read') .. ' and narrate.', true)
  end
  local function try()
    if S.ended then return reply(prompt.ended) end
    if S.inbox and name ~= 'narrate' and name ~= 'log_decision' then
      local m, raw = S.inbox, S.inbox_raw
      S.inbox, S.inbox_raw = nil, false
      if name == 'say' or name == 'done' then
        -- it was about to wait for the user anyway: show what it said, hand over the message
        local said = vim.trim(args.message or args.summary or '')
        if said ~= '' then
          chat.append('agent', said)
          ui.event(name == 'say' and '💬' or '✔', said, 'PairupAgent')
        end
        return reply(tracker.with_changes(raw and m or ('The user says:\n\n' .. m)))
      end
      if raw then return reply(tracker.with_changes(m) .. NOT_RUN) end
      return reply(tracker.with_changes(prompt.interrupted(m)))
    end
    if not may_run(name) then
      table.insert(S.held, try)
      ui.render()
      return
    end
    local report = tracker.collect()
    if S.carry_note then
      report = (report and (report .. '\n\n') or '') .. S.carry_note
      S.carry_note = nil
    end
    local out = reply
    if report then
      if MUTATING[name] then return reply(report .. NOT_RUN) end
      out = function(text, err) reply((text or '') .. '\n\n' .. report, err) end
    end
    require('pairup.tools').call(name, args, out)
  end
  try()
end

-- Commands -------------------------------------------------------------------
local function need_session()
  if S.session and not S.ended then return true end
  ui.notify('no pairup session in this editor; ask your agent to start one, or :Pairup <id>', vim.log.levels.WARN)
  return false
end

function M.play()
  if not need_session() then return end
  S.playing = true
  S.started = true
  attention.activity(false)
  ui.event('▶', 'playing', 'PairupTitle')
  flush_held()
  ui.render()
end

function M.pause()
  if not need_session() then return end
  S.playing = false
  S.answering = false
  tracker.on_pause()
  ui.event('⏸', 'paused — look around, change things; the agent will be told what you changed', 'PairupTitle')
  ui.render()
end

function M.toggle()
  if S.playing then M.pause() else M.play() end
end

--- sel: code selected in the editor ({ rel, s, e, text, lang }) to attach to the next message.
function M.ask(sel)
  if not need_session() then return end
  if S.playing then M.pause() end
  if sel then
    S.attachment = sel
    chat.set_attachment(('%s:%d-%d'):format(sel.rel, sel.s, sel.e))
  end
  S.chatting = true
  ui.render()
  chat.open()
end

--- Lines l1..l2 of the current buffer (or, from visual mode, exactly what is selected).
local function selection_of(buf, l1, l2, region)
  local name = vim.api.nvim_buf_get_name(buf)
  local real = name ~= '' and vim.bo[buf].buftype == ''
  local lines = region or vim.api.nvim_buf_get_lines(buf, l1 - 1, l2, false)
  return {
    rel = real and U.relpath(name) or '(unsaved buffer)', path = real and name or nil, s = l1, e = l2,
    text = table.concat(lines, '\n'), lang = vim.bo[buf].filetype,
  }
end

--- Ask about the code selected in visual mode (what the user sees selected, even part of a line).
function M.ask_visual()
  local mode = vim.fn.mode()
  local p1, p2 = vim.fn.getpos('v'), vim.fn.getpos('.')
  local region = vim.fn.getregion(p1, p2, { type = mode })
  local buf = vim.api.nvim_get_current_buf()
  local l1, l2 = math.min(p1[2], p2[2]), math.max(p1[2], p2[2])
  vim.cmd('normal! \27')
  M.ask(selection_of(buf, l1, l2, region))
end

--- :[range]PairupAsk — whole lines; without a range, an ordinary ask.
function M.ask_range(l1, l2)
  if not l1 then return M.ask() end
  M.ask(selection_of(vim.api.nvim_get_current_buf(), l1, l2))
end

--- A message typed into the chat modal.
function M.user_message(text)
  local sel = S.attachment
  S.attachment = nil
  chat.set_attachment(nil)
  if not sel then
    chat.append('you', text)
    ui.event('»', text, 'PairupUser')
    return M.deliver(text)
  end
  local shown = U.split_lines(sel.text)
  if #shown > 20 then shown = vim.list_extend(vim.list_slice(shown, 1, 20), { '…' }) end
  chat.append('you', ('📎 %s:%d-%d\n```%s\n%s\n```\n\n%s'):format(sel.rel, sel.s, sel.e, sel.lang or '', table.concat(shown, '\n'), text))
  ui.event('»', ('📎 %s:%d-%d\n%s'):format(sel.rel, sel.s, sel.e, text), 'PairupUser')
  M.deliver(prompt.selection(sel, text))
end

function M.detach()
  S.attachment = nil
  chat.set_attachment(nil)
end

--- Get `text` to the agent by the quickest route. raw = an instruction (mode
--- switch, diagram pick, relayed design change) rather than something the user said.
function M.deliver(text, raw)
  if not raw then S.answering = true end
  if S.chat_waiter then
    local w = S.chat_waiter
    S.chat_waiter = nil
    ui.render()
    return w(tracker.with_changes(raw and text or ('The user replies:\n\n' .. text)), raw)
  end
  if typer.current then
    -- report the user's other changes before the rollback touches the buffer
    typer.abort('interrupted', tracker.with_changes(text))
    return
  end
  if S.inbox then
    S.inbox = S.inbox .. '\n\n' .. text
    S.inbox_raw = S.inbox_raw and raw or false
  else
    S.inbox, S.inbox_raw = text, raw or false
  end
  if #S.held > 0 then return flush_held() end
  if not raw then chat.append('system', 'Queued: the agent gets this at its next step in the editor.') end
end

function M.continue()
  chat.close()
  S.chatting = false
  if S.show_waiter then
    -- a tour stop is waiting: continue = next
    M.play()
    return S.show_waiter()
  end
  if S.chat_waiter and not S.finished then
    local w = S.chat_waiter
    S.chat_waiter = nil
    w(tracker.with_changes(S.mode == 'tour' and prompt.continue_tour or prompt.continue))
  end
  M.play()
end

-- Tour -------------------------------------------------------------------------
function M.next()
  if not need_session() then return end
  if not S.playing then M.play() end
  require('pairup.tour').next()
end

function M.prev()
  if not need_session() then return end
  require('pairup.tour').prev()
end

--- Switch between implement and tour mode (target nil = the other one).
--- text: what to explain / implement; asked for when nil.
function M.switch_mode(target, text)
  if not need_session() then return end
  target = target or (S.mode == 'tour' and 'implement' or 'tour')
  if text == nil then
    local q = target == 'tour' and 'Tour: what should the agent explain? '
        or 'Implement: what should the agent do? (empty = what the brief says) '
    return vim.ui.input({ prompt = q }, function(answer)
      if answer == nil then return end
      M.switch_mode(target, answer)
    end)
  end
  S.mode = target
  S.stop_view = nil
  local t = layout.current()
  if t then layout.ensure_panels(t) end
  ui.event('⇄', target .. ' mode' .. (text ~= '' and (': ' .. text) or ''), 'PairupTitle')
  S.playing, S.started = true, true
  M.deliver(prompt.switch(target, text), true)
  flush_held()
  ui.render()
end

function M.skip()
  if not typer.skip() then ui.notify('nothing is being typed') end
end

function M.speed(wpm)
  wpm = tonumber(wpm)
  if not wpm then return ui.notify(('speed: %d wpm ×%d'):format(S.wpm, S.mult)) end
  S.wpm, S.mult = math.max(10, wpm), 1
  ui.render()
end

--- Fast-forward: each press doubles the typing speed (up to ×16).
function M.faster()
  S.mult = S.mult >= 16 and 16 or S.mult * 2
  ui.render()
  vim.api.nvim_echo({ { ('pairup: ×%d  (%d wpm)'):format(S.mult, S.wpm * S.mult) } }, false, {})
end

function M.normal_speed()
  S.mult = 1
  ui.render()
  vim.api.nvim_echo({ { ('pairup: ×1  (%d wpm)'):format(S.wpm) } }, false, {})
end

function M.trail()
  local items, seen = {}, {}
  for i = #S.trail, 1, -1 do
    local t = S.trail[i]
    local key = t.path .. t.kind
    if not seen[key] then
      seen[key] = true
      table.insert(items, 1, { filename = t.path, lnum = t.lnum, text = t.kind })
    end
  end
  vim.fn.setqflist({}, ' ', { title = 'pairup trail', items = items })
  vim.cmd('copen')
end

function M.decisions()
  vim.cmd('split ' .. vim.fn.fnameescape(require('pairup.tools').decisions_file()))
end

local function brief_lines()
  local lines = U.split_lines('# ' .. (S.title ~= '' and S.title or ('pairup session ' .. (S.session or '?'))))
  vim.list_extend(lines, { '', '_' .. S.mode .. ' · ' .. (S.cwd or '') .. '_', '' })
  vim.list_extend(lines, U.split_lines(vim.trim(S.brief or '')))
  for _, u in ipairs(S.updates or {}) do
    vim.list_extend(lines, { '', '## Update (' .. os.date('%H:%M', math.floor(u.at or os.time())) .. ')', '' })
    vim.list_extend(lines, U.split_lines(vim.trim(u.text or '')))
  end
  return lines
end

local function brief_buf()
  local b = ui.panel_buf('pairup://brief', 'markdown')
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_lines(b, 0, -1, false, brief_lines())
  vim.bo[b].modifiable = false
  return b
end

--- Show the brief the agent works from (and updates relayed since).
function M.brief()
  if not need_session() then return end
  local b = brief_buf()
  local w = vim.fn.bufwinid(b)
  if w ~= -1 then return vim.api.nvim_set_current_win(w) end
  vim.cmd('botright vsplit')
  vim.api.nvim_win_set_buf(0, b)
  vim.wo.wrap, vim.wo.linebreak = true, true
end

--- End the session: the agent is told to stop; the editor is free for a new one.
function M.end_session()
  if not S.session or S.ended then return ui.notify('no running session') end
  S.ended = true
  attention.stop_watch()
  require('pairup.review').clear()
  chat.close()
  S.chatting = false
  if typer.current then typer.abort('interrupted', prompt.ended) end
  if S.chat_waiter then
    local w = S.chat_waiter
    S.chat_waiter = nil
    w(prompt.ended, true)
  end
  S.show_waiter = nil
  flush_held()
  server.set({ session = vim.NIL })
  os.remove(server.session_path(S.session))
  persist.remove(S.session)
  persist.remember(vim.fn.getcwd(-1, -1), nil)
  ui.event('■', 'session ended', 'PairupTitle')
  ui.render()
end

function M.help()
  local lines = { 'pairup keys' .. (S.session and '' or '  (no session in this editor)'), '' }
  for _, k in ipairs(M.key_order) do
    local lhs = M.config.keys[k]
    if lhs then lines[#lines + 1] = ('  %-12s %s'):format(lhs, M.key_desc[k]) end
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = '  in the panels: <Space> play/pause, a ask, s skip, f faster, F 1×, n/N next/previous stop, ? help'
  lines[#lines + 1] = '  in the diagram: <CR> on a box revisits its stop (or asks the agent to show it)'
  vim.api.nvim_echo({ { table.concat(lines, '\n') } }, false, {})
end

-- Sessions ---------------------------------------------------------------------
--- Take on a session: s = { id, mode, title, brief, project, updates }.
function M.attach(s)
  if S.session == s.id and not S.ended then return true end
  if S.session and not S.ended then
    return nil, ('this editor already has pairup session %s; end it first (:PairupEnd)'):format(S.session)
  end
  if not vim.g.pairup_setup_done then M.setup(vim.g.pairup_config or {}) end
  chat.close()
  require('pairup.review').clear()
  S.reset()
  layout.reset()
  S.session, S.title, S.brief = s.id, s.title or '', s.brief or ''
  S.updates = type(s.updates) == 'table' and s.updates or {}
  S.mode = s.mode == 'tour' and 'tour' or 'implement'
  S.cwd = s.project or vim.fn.getcwd()
  layout.ensure_tab(U.root_of(S.cwd))
  tracker.on_pause()
  server.set({ session = s.id })
  attention.start_watch()
  brief_buf()
  local saved = persist.load(s.id)
  if saved then persist.restore(saved) end
  persist.remember(vim.fn.getcwd(-1, -1), s.id)
  ui.event('●', ('session %s: %s%s\nin %s'):format(s.id, S.mode == 'tour' and 'tour' or 'implementation',
    S.title ~= '' and (' — ' .. S.title) or '', S.cwd), 'PairupTitle')
  local k = M.config.keys
  if S.mode == 'tour' then
    ui.event('·', ('%s next stop · %s previous · %s ask · %s brief · %s all keys'):format(
      k.next or ':PairupNext', k.prev or ':PairupPrev', k.ask or ':PairupAsk', k.brief or ':PairupBrief',
      k.help or ':PairupHelp'), 'PairupTool')
  else
    ui.event('·', ('%s to start · %s to talk · %s brief · %s all keys'):format(
      k.toggle or ':PairupPlay', k.ask or ':PairupAsk', k.brief or ':PairupBrief', k.help or ':PairupHelp'), 'PairupTool')
  end
  ui.render()
  -- a tour is read-only, so it starts right away; an implementation waits for play
  local auto = M.config.autostart
  if auto == nil then auto = S.mode == 'tour' end
  if auto then vim.schedule(M.play) end
  return true
end

--- :Pairup [id] — attach a session that is waiting for an editor.
function M.claim(id)
  if id and id ~= '' then
    local s = server.read_session(id)
    if not s then return ui.notify('no pairup session ' .. id .. ' (see `pairup list`)', vim.log.levels.WARN) end
    if not server.socket() then server.start() end
    local ok, err = M.attach(s)
    if not ok then return ui.notify(err, vim.log.levels.WARN) end
    s.editor = server.socket()
    server.write_session(s)
    return
  end
  local open = server.open_sessions()
  if #open == 0 then
    return ui.notify('no session is waiting for an editor; ask your agent to start one (pairup skill)')
  end
  if #open == 1 then return M.claim(open[1].id) end
  vim.ui.select(open, {
    prompt = 'pairup session',
    format_item = function(s) return ('%s  %-9s %s  %s'):format(s.id, s.mode, s.title or '', s.project or '') end,
  }, function(choice) if choice then M.claim(choice.id) end end)
end

local function link(conn, sid)
  if sid ~= S.session or conn.sessions[sid] then return end
  conn.sessions[sid] = true
  S.links = S.links + 1
  if S.disconnected then
    S.disconnected = false
    ui.event('●', 'agent reconnected', 'PairupTitle')
    ui.render()
  end
end

local function status_text()
  local out = { ('session %s, %s mode%s'):format(S.session, S.mode, S.title ~= '' and (' — ' .. S.title) or '') }
  local st = vim.g.pairup_status or ''
  out[#out + 1] = 'state: ' .. st
  if #S.plan > 0 then
    out[#out + 1] = S.mode == 'tour' and 'outline:' or 'plan:'
    for _, it in ipairs(S.plan) do out[#out + 1] = ('  %s. [%s] %s'):format(it.id, it.status, it.title) end
  end
  if S.mode == 'tour' then out[#out + 1] = ('stops shown: %d'):format(#S.stops) end
  local touched = vim.tbl_keys(S.touched)
  if #touched > 0 then
    table.sort(touched)
    out[#out + 1] = 'files changed: ' .. table.concat(vim.tbl_map(U.relpath, touched), ', ')
  end
  local log = vim.api.nvim_buf_get_lines(ui.log_buf(), 0, -1, false)
  out[#out + 1] = 'recent activity:'
  for i = math.max(1, #log - 15), #log do
    if log[i] ~= '' then out[#out + 1] = '  ' .. log[i] end
  end
  return table.concat(out, '\n')
end

local function serve_handlers()
  local H = server.handlers
  H.ping = function(_, respond) respond(server.info()) end
  H.attach = function(p, respond, conn)
    local ok, err = M.attach(p)
    if not ok then return respond(nil, err) end
    link(conn, p.id)
    respond({ ok = true })
  end
  H.hello = function(p, respond, conn)
    if p.session ~= S.session or S.ended then return respond(nil, 'session ' .. tostring(p.session) .. ' is not in this editor') end
    link(conn, p.session)
    respond({ ok = true })
  end
  H.call = function(p, respond, conn)
    if p.session ~= S.session then return respond(nil, 'session ' .. tostring(p.session) .. ' is not in this editor') end
    link(conn, p.session)
    M.call(p.tool, p.args or {}, function(text, is_error)
      ui.render()
      respond({ text = text, isError = is_error or false })
    end)
  end
  H.relay = function(p, respond, conn)
    if p.session ~= S.session or S.ended then return respond(nil, 'session ' .. tostring(p.session) .. ' is not in this editor') end
    link(conn, p.session)
    table.insert(S.updates, { at = os.time(), text = p.message })
    brief_buf()
    ui.event('↪', 'from the main conversation:\n' .. p.message, 'PairupDecision')
    local msg = prompt.relayed(p.message)
    if S.finished and S.chat_waiter then
      M.deliver(msg, true) -- the agent is idle, waiting in done: hand it over now
    else
      -- don't yank the user out of a stop or a conversation: it goes with the agent's next step
      S.inbox = S.inbox and (S.inbox .. '\n\n' .. msg) or msg
      S.inbox_raw = true
      if #S.held > 0 then flush_held() end
    end
    ui.render()
    respond({ ok = true })
  end
  H.status = function(p, respond)
    if p.session ~= S.session then return respond(nil, 'session ' .. tostring(p.session) .. ' is not in this editor') end
    respond({ text = status_text() })
  end
  if vim.env.PAIRUP_TEST == '1' then
    -- test hook (tests/test_hub.py): drive the session like a user would
    H.test = function(p, respond)
      local a = p.arg
      if p.cmd == 'state' then
        local log = vim.api.nvim_buf_get_lines(ui.log_buf(), 0, -1, false)
        return respond({ session = S.session or vim.NIL, mode = S.mode, status = ui.status_line(), stops = #S.stops,
          plan = #S.plan, diagram = S.diagram ~= nil,
          log = log, editorSession = server.info().session,
          notifications = { count = attention.count, sent = attention.sent, focused = attention.focused == nil and vim.NIL or attention.focused },
          quiet = S.quiet, attachment = S.attachment and { rel = S.attachment.rel, s = S.attachment.s, e = S.attachment.e } or vim.NIL,
          notice = ui.last_notice or vim.NIL,
          review = S.review_buf and vim.api.nvim_buf_is_valid(S.review_buf) and require('pairup.review').inspect(S.review_buf) or vim.NIL })
      elseif p.cmd == 'message' then M.user_message(a)
      elseif p.cmd == 'askSelection' then
        -- select lines of a file and ask about them, like the visual-mode key would
        if not (S.session and not S.ended) then ui.notify('no pairup session in this editor') return respond({ ok = false, notice = ui.last_notice }) end
        local path = U.abspath(a.path)
        local buf = U.file_buf(path)
        vim.api.nvim_set_current_buf(buf)
        M.ask(selection_of(buf, a.start, a['end']))
        if a.text then M.user_message(a.text) end
      elseif p.cmd == 'end' then M.end_session()
      elseif p.cmd == 'next' then M.next()
      elseif p.cmd == 'play' then M.play()
      elseif p.cmd == 'claim' then M.claim(a)
      elseif p.cmd == 'pause' then M.pause()
      elseif p.cmd == 'continue' then M.continue()
      elseif p.cmd == 'wpm' then S.wpm = tonumber(a)
      elseif p.cmd == 'focus' then attention.focused = a
      elseif p.cmd == 'userEdit' then
        -- the user types a line into a file (unsaved)
        local b = U.file_buf(U.abspath(a.path))
        vim.api.nvim_buf_set_lines(b, a.line, a.line, false, { a.text })
      else return respond(nil, 'unknown test command ' .. tostring(p.cmd)) end
      respond({ ok = true })
    end
  end
  server.on_disconnect = function(conn)
    if not (S.session and conn.sessions[S.session]) then return end
    S.links = S.links - 1
    if S.links <= 0 and not S.ended then
      S.disconnected = true
      ui.event('⚠', 'the agent disconnected (did its Claude Code / opencode exit?)', 'PairupWarn')
      ui.render()
    end
  end
end

-- Setup ----------------------------------------------------------------------
M.key_order = { 'toggle', 'ask', 'continue', 'next', 'prev', 'mode', 'skip', 'faster', 'normal', 'brief', 'trail', 'decisions', 'stop', 'help' }
M.key_desc = {
  toggle = 'play / pause', ask = 'pause & chat with the agent (visual mode: about the selection)', continue = 'close chat & continue',
  next = 'tour: next stop', prev = 'tour: previous stop', mode = 'switch tour ⇄ implement mode',
  skip = 'finish the current edit instantly', faster = 'fast-forward: double typing speed',
  normal = 'normal typing speed', brief = 'the brief the agent works from', trail = 'files read/edited (quickfix)',
  decisions = 'decision log', stop = 'end the session', help = 'show these keys',
}
M.config = {
  wpm = 100,
  autostart = nil, -- nil: tours start right away, implementations wait for play
  notify = 'auto', -- when it is your turn: 'auto' | 'osc' | 'herdr' | 'desktop' | false (see README)
  notify_osc = 9,  -- escape for 'osc': 9 or 777
  notify_after = 15, -- seconds a tour stop waits before it notifies (asking/done notify at once)
  quiet_minutes = 10, -- warn when the agent made no call for this long (0 = off)
  keys = {
    toggle = '<leader>pp', ask = '<leader>pa', continue = '<leader>pc', skip = '<leader>ps',
    next = '<leader>pn', prev = '<leader>pN', mode = '<leader>pi',
    faster = '<leader>pf', normal = '<leader>pF', brief = '<leader>pb', trail = '<leader>pt',
    decisions = '<leader>pd', stop = '<leader>px', help = '<leader>p?',
  },
  -- single keys inside the plan/activity panels
  panel_keys = { toggle = '<Space>', ask = 'a', skip = 's', faster = 'f', normal = 'F', help = '?', next = 'n', prev = 'N' },
}

local function actions()
  return {
    toggle = M.toggle, ask = M.ask, continue = M.continue, skip = M.skip, faster = M.faster,
    next = M.next, prev = M.prev, mode = function() M.switch_mode() end,
    normal = M.normal_speed, brief = M.brief, trail = M.trail, decisions = M.decisions,
    stop = M.end_session, help = M.help,
  }
end

function M.panel_keymaps(buf)
  local acts = actions()
  for k, lhs in pairs(M.config.panel_keys or {}) do
    if lhs and acts[k] then
      vim.keymap.set('n', lhs, acts[k], { buffer = buf, nowait = true, silent = true, desc = 'pairup ' .. k })
    end
  end
end

function M.setup(opts)
  vim.g.pairup_setup_done = true
  M.config = vim.tbl_deep_extend('force', M.config, opts or {})
  S.wpm = M.config.wpm
  hl_defaults()
  vim.api.nvim_create_autocmd('ColorScheme', { callback = hl_defaults })
  chat.on_send = M.user_message
  chat.on_continue = M.continue
  chat.on_detach = M.detach
  tracker.setup()
  attention.setup()
  if M.config.ignore_changes then vim.list_extend(tracker.ignore, M.config.ignore_changes) end
  ui.on_panel_created = M.panel_keymaps
  local acts = actions()
  for k, lhs in pairs(M.config.keys or {}) do
    if lhs and acts[k] then
      local existing = vim.fn.maparg(lhs, 'n', false, true)
      if vim.tbl_isempty(existing) or (existing.desc or ''):match('^pairup') then
        vim.keymap.set('n', lhs, acts[k], { desc = 'pairup ' .. M.key_desc[k] })
        if k == 'ask' then -- select code, then ask about it
          local x = vim.fn.maparg(lhs, 'x', false, true)
          if vim.tbl_isempty(x) or (x.desc or ''):match('^pairup') then
            vim.keymap.set('x', lhs, function()
              if not need_session() then return vim.cmd('normal! \27') end
              M.ask_visual()
            end, { desc = 'pairup ask about the selection' })
          end
        end
      else
        M.config.keys[k] = nil -- taken by the user's config: leave it alone
      end
    end
  end
  serve_handlers()
  if M.config.listen ~= false and not vim.g.pairup_no_listen then
    server.start()
    -- restarted in a directory whose session lost its editor: take it back
    vim.schedule(function() pcall(persist.reattach) end)
  end
end

return M
