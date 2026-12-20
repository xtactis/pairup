-- opencode (v2) adapter. Talks to the opencode background service, the same
-- server the TUI uses (it owns the sessions, so it is the one that can fork them):
--   * forks the design session and gives the fork a permission ruleset that asks
--     for every tool call; each permission.asked is our gate,
--   * registers the pairup tools as a local MCP server whose process
--     (bin/pairup-mcp-bridge) connects back into this neovim,
--   * puts the pairup rules in a durable instruction entry,
--   * follows the session over the /api/event SSE stream.
local S = require('pairup.state')
local U = require('pairup.util')
local ui = require('pairup.ui')
local prompt = require('pairup.prompt')

local M = { deferred_tools = false, post_notes = false }
M.handlers = {}

local svc            -- { url, auth }
local sse            -- curl process following /api/event
local ready = false  -- fork + setup finished
local queue = {}     -- messages to send once ready
local tool_names = {}
local mcp_location
local children = {}  -- child session id -> { title, agent, running } (research subagents)
M.research_agents = { explore = true, general = true }

local function count_running()
  local n = 0
  for _, c in pairs(children) do if c.running then n = n + 1 end end
  S.subagents = n
end

local function bin()
  if vim.g.pairup_opencode_bin then return vim.g.pairup_opencode_bin end
  local v2 = vim.fn.expand('~/.opencode/bin/opencode')
  if vim.fn.executable(v2) == 1 then return v2 end
  return 'opencode'
end

local function service_file()
  local base = vim.env.XDG_STATE_HOME or (vim.env.HOME .. '/.local/state')
  return base .. '/opencode/service.json'
end

local function read_service()
  local f = io.open(service_file(), 'r')
  if not f then return nil end
  local ok, d = pcall(vim.json.decode, f:read('*a'))
  f:close()
  if not ok or not d.url or not d.password then return nil end
  if d.pid and vim.uv.kill(d.pid, 0) ~= 0 then return nil end
  return { url = d.url, auth = 'Basic ' .. vim.base64.encode('opencode:' .. d.password) }
end

local function ensure_service()
  svc = read_service()
  if svc then return true end
  vim.system({ bin(), 'service', 'start' }):wait(30000)
  vim.wait(15000, function() svc = read_service(); return svc ~= nil end, 200)
  return svc ~= nil
end

-- curl reads the auth header from stdin so the password never shows in `ps`
local function curl_config()
  return ('header = "Authorization: %s"\n'):format(svc.auth)
end

local function enc(s) return (s:gsub('[^%w%-%._~/]', function(c) return ('%%%02X'):format(c:byte()) end)) end

--- HTTP request; cb(status, decoded_json_or_text)
local function request(method, path, body, cb)
  local args = { 'curl', '-sS', '--globoff', '-K', '-', '-X', method, '-w', '\n%{http_code}',
    '-H', 'Content-Type: application/json', svc.url .. path }
  if body ~= nil then vim.list_extend(args, { '--data-binary', vim.json.encode(body) }) end
  vim.system(args, { text = true, stdin = curl_config() }, function(r)
    vim.schedule(function()
      local out = r.stdout or ''
      local code = tonumber(out:match('(%d+)%s*$')) or 0
      local text = out:gsub('\n?%d+%s*$', '')
      local ok, d = pcall(vim.json.decode, text, { luanil = { object = true } })
      if code >= 400 or code == 0 then U.log(('opencode %s %s -> %d %s'):format(method, path, code, text:sub(1, 300))) end
      if cb then cb(code, ok and d or text) end
    end)
  end)
end

local function loc_query()
  return 'location[directory]=' .. enc(mcp_location)
end

-- Gate ------------------------------------------------------------------------
local function classify(ev)
  local action = ev.action or ''
  local p = action:match('^pairup_(.+)$')
  local kind = 'other'
  if p == 'say' then kind = 'say'
  elseif p == 'edit' or p == 'write' or action == 'shell' or action == 'edit' then kind = 'mutating' end
  local id = ev.source and ev.source.id or ev.id
  local info = { id = id, name = action, kind = kind, bash = action == 'shell',
    subagent = ev.sessionID ~= S.fork_id }
  if not info.subagent then
    if action == 'read' and S.mode ~= 'tour' then
      info.redirect = 'In pairup mode, read files with ' .. prompt.tool('read')
          .. ' so the user sees them (or have the explore subagent search for you).'
    elseif action == 'subagent' and not M.research_agents[(ev.resources or {})[1] or ''] then
      info.redirect = 'In pairup mode only the explore and general subagents are available, for '
          .. 'research and experiments. Code changes are yours, through the pairup tools.'
    end
  end
  return info
end

local function reply_permission(ev, decision, message)
  request('POST', ('/api/session/%s/permission/%s/reply'):format(ev.sessionID, ev.id),
    { decision = decision, message = message })
end

local function on_permission(ev)
  local info = classify(ev)
  M.handlers.pre_tool(info, function(d)
    if not d.allow then return reply_permission(ev, 'reject', d.deny) end
    if ev.action ~= 'shell' then return reply_permission(ev, 'once') end
    -- shell commands: ask the user, like Claude Code's permission prompts
    require('pairup.approve').request({
      tool_name = 'shell', display_name = 'shell command',
      input = { command = table.concat(ev.resources or {}, '\n') },
      permission_suggestions = (ev.save and #ev.save > 0) and ev.save or nil,
    }, function(resp)
      if resp.behavior == 'allow' then
        reply_permission(ev, resp.updatedPermissions and 'always' or 'once')
      else
        reply_permission(ev, 'reject', resp.message)
      end
    end)
  end)
end

-- Events ----------------------------------------------------------------------
local function short(s, n)
  s = tostring(s or ''):gsub('\n', ' ⏎ ')
  return #s > n and (s:sub(1, n) .. '…') or s
end

local function content_text(c)
  local t = {}
  for _, b in ipairs(c or {}) do if b.type == 'text' then t[#t + 1] = b.text end end
  return table.concat(t, '\n')
end

local function on_event(o)
  local t, d = o.type, o.data or {}
  if vim.env.PAIRUP_DEBUG and t ~= 'session.text.delta' and t ~= 'session.tool.input.delta'
      and t ~= 'session.reasoning.delta' then
    U.log('ev ' .. t .. ' ' .. vim.json.encode(d):sub(1, 300))
  end
  if t == 'permission.asked' then
    if d.sessionID == S.fork_id or children[d.sessionID] then on_permission(d) end
    return
  end
  if t == 'session.created' and d.parentID and (d.parentID == S.fork_id or children[d.parentID]) then
    children[d.sessionID] = { title = d.title or '?', agent = d.agent or '?' }
    ui.event('🔎', ('%s: %s'):format(d.agent or 'subagent', d.title or ''), 'PairupActive')
    return
  end
  local child = children[d.sessionID]
  if child then
    -- a research agent at work: show its tool calls and when it finishes, not its prose
    if t == 'session.execution.started' then
      child.running = true
      count_running()
      ui.render()
    elseif t == 'session.execution.succeeded' or t == 'session.execution.failed' or t == 'session.execution.interrupted' then
      child.running = false
      count_running()
      ui.event('🔎', ('%s %s: %s'):format(child.agent, t:match('[^.]+$'), child.title), 'PairupActive')
      ui.render()
    elseif t == 'session.tool.input.started' then
      tool_names[d.id] = d.name
    elseif t == 'session.tool.called' then
      local inp = d.input or {}
      local what = inp.command or inp.path or inp.pattern or inp.query or inp.url or vim.json.encode(inp)
      ui.event('  🔎', (tool_names[d.id] or '?') .. ' ' .. short(what, 140), 'PairupTool')
    elseif t == 'session.tool.success' or t == 'session.tool.failed' then
      local name = tool_names[d.id] or '?'
      local note = M.handlers.post_tool({ id = d.id, name = name, bash = name == 'shell', subagent = true })
      if note then S.carry_note = (S.carry_note and (S.carry_note .. '\n\n') or '') .. note end
    elseif t == 'session.step.ended' and type(d.cost) == 'number' then
      S.cost = S.cost + d.cost
    end
    return
  end
  if d.sessionID ~= S.fork_id then return end
  if t == 'session.execution.started' then
    S.busy = true
    ui.render()
  elseif t == 'session.text.started' then
    ui.stream_start()
  elseif t == 'session.text.delta' then
    ui.stream_delta(d.delta or '')
  elseif t == 'session.text.ended' then
    ui.stream_end()
    ui.narrate(d.text or '', true)
  elseif t == 'session.tool.input.started' then
    tool_names[d.id] = d.name
  elseif t == 'session.tool.called' then
    local name = tool_names[d.id] or '?'
    if name == 'subagent' then
      -- announced when the child session appears
    elseif name == 'shell' then
      ui.event('$', short((d.input or {}).command, 300), 'PairupTool')
    elseif not name:match('^pairup_') then
      ui.event('▸', name .. ' ' .. short(vim.json.encode(d.input or {}), 160), 'PairupTool')
    end
  elseif t == 'session.tool.success' or t == 'session.tool.failed' then
    local name = tool_names[d.id] or '?'
    if name == 'shell' then
      local lines = U.split_lines(vim.trim(content_text(d.content)))
      local shown = vim.list_slice(lines, math.max(1, #lines - 3), #lines)
      if #lines > #shown then table.insert(shown, 1, ('… %d lines'):format(#lines - #shown)) end
      if #shown > 0 and shown[#shown] ~= '' then
        ui.event(t == 'session.tool.failed' and '✗' or '›', table.concat(shown, '\n'),
          t == 'session.tool.failed' and 'PairupWarn' or 'PairupTool')
      end
    end
    -- no way to attach a note to this result: carry it to the next tool boundary
    local note = M.handlers.post_tool({ id = d.id, name = name, bash = name == 'shell' })
    if note then S.carry_note = (S.carry_note and (S.carry_note .. '\n\n') or '') .. note end
  elseif t == 'session.step.started' and d.model then
    S.model_actual = (d.model.providerID or '?') .. '/' .. (d.model.id or '?')
    ui.render()
  elseif t == 'session.step.ended' then
    if type(d.cost) == 'number' then S.cost = S.cost + d.cost end
  elseif t == 'session.execution.succeeded' or t == 'session.execution.failed' or t == 'session.execution.interrupted' then
    S.busy = false
    ui.event('■', 'turn finished (' .. t:match('[^.]+$') .. ')', t == 'session.execution.succeeded' and 'PairupTitle' or 'PairupWarn')
    ui.render()
    M.handlers.on_turn_end()
  end
end

local function follow_events()
  local partial = ''
  sse = vim.system({ 'curl', '-sN', '-K', '-', svc.url .. '/api/event' }, {
    stdin = curl_config(),
    stdout = function(_, data)
      if not data then return end
      partial = partial .. data
      while true do
        local nl = partial:find('\n', 1, true)
        if not nl then break end
        local line = partial:sub(1, nl - 1):gsub('\r$', '')
        partial = partial:sub(nl + 1)
        local payload = line:match('^data:%s*(.*)$')
        if payload and payload ~= '' then
          vim.schedule(function()
            local ok, o = pcall(vim.json.decode, payload, { luanil = { object = true } })
            if ok then
              local ok2, err = pcall(on_event, o)
              if not ok2 then U.log('opencode event error: ' .. tostring(err)) end
            end
          end)
        end
      end
    end,
  }, function(r)
    vim.schedule(function()
      sse = nil
      if S.started then
        ui.event('●', 'lost the opencode event stream (' .. tostring(r.code) .. ')', 'PairupWarn')
        S.started = false
        ui.render()
      end
    end)
  end)
end

-- Lifecycle -------------------------------------------------------------------
local function flush()
  ready = true
  for _, text in ipairs(queue) do M.send_user(text) end
  queue = {}
end

local function fail(msg)
  ui.event('✗', 'opencode: ' .. msg, 'PairupWarn')
  ui.notify('opencode: ' .. msg, vim.log.levels.ERROR)
  S.started = false
  ui.render()
end

function M.start()
  if S.started then return true end
  if not ensure_service() then
    ui.notify('could not reach the opencode background service (' .. bin() .. ' service start)', vim.log.levels.ERROR)
    return false
  end
  S.started, ready, queue, children = true, false, {}, {}
  mcp_location = vim.fn.resolve(S.cwd)
  follow_events()
  local sock = require('pairup.mcp').serve()
  -- <repo>/lua/pairup/adapters/opencode.lua -> <repo>/bin/pairup-mcp-bridge
  local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h')
  local bridge = vim.fs.joinpath(root, 'bin', 'pairup-mcp-bridge')
  -- 1. fork the design session
  request('POST', '/api/session/' .. S.session .. '/fork', vim.empty_dict(), function(code, d)
    if code ~= 200 or type(d) ~= 'table' or not d.data then return fail('fork failed (' .. code .. ')') end
    S.fork_id = d.data.id
    ui.event('●', ('agent started (opencode fork %s)'):format(S.fork_id), 'PairupTitle')
    ui.render()
    -- 2. gate every tool; built-in read/edit are replaced by the pairup tools
    request('PATCH', '/api/session/' .. S.fork_id, { permissions = {
      { action = '*', resource = '*', effect = 'ask' },
      -- built-in edits are off for the fork and its research subagents (they inherit
      -- these rules); the main agent's built-in read is redirected by the gate instead,
      -- so research subagents can still read
      { action = 'edit', resource = '*', effect = 'deny' },
    } }, function(c2)
      if c2 >= 300 then return fail('setting permissions failed (' .. c2 .. ')') end
      -- 3. the pairup tools
      request('PUT', '/api/experimental/mcp/pairup?' .. loc_query(), { config = {
        type = 'local', command = { 'python3', '-I', bridge, sock }, codemode = false,
        timeout = { execution = 86400000 },
      } }, function(c3)
        if c3 >= 300 then return fail('registering the pairup tools failed (' .. c3 .. ')') end
        -- 4. the rules
        request('PUT', ('/api/experimental/session/%s/instructions/entries/pairup'):format(S.fork_id),
          { value = prompt.system() }, function(c4)
            if c4 >= 300 then return fail('setting instructions failed (' .. c4 .. ')') end
            if S.model then M.set_model(S.model) end
            flush()
          end)
      end)
    end)
  end)
  return true
end

function M.send_user(text)
  if not ready then
    table.insert(queue, text)
    return
  end
  S.busy = true
  request('POST', ('/api/session/%s/prompt'):format(S.fork_id), { text = text })
  ui.render()
end

local function model_ref(name)
  local provider, id = name:match('^([^/]+)/(.+)$')
  if not provider then return nil end
  return { providerID = provider, id = id }
end

function M.set_model(name)
  local ref = model_ref(name)
  if not ref then return ui.notify('opencode models look like provider/model, e.g. openrouter/anthropic/claude-sonnet-5.5') end
  if S.fork_id then request('POST', ('/api/session/%s/model'):format(S.fork_id), { model = ref }) end
end

function M.list_models(cb)
  if not svc and not ensure_service() then return cb({}) end
  request('GET', '/api/model', nil, function(_, d)
    local out = {}
    local items = type(d) == 'table' and (d.data or d) or {}
    for _, m in ipairs(items) do
      if type(m) == 'table' and m.id then out[#out + 1] = (m.providerID or m.provider or '?') .. '/' .. m.id end
    end
    table.sort(out)
    cb(out)
  end)
end

function M.interrupt()
  if S.fork_id then request('POST', ('/api/session/%s/interrupt'):format(S.fork_id)) end
end

function M.stop()
  if svc and mcp_location then
    -- synchronous: this runs on VimLeavePre
    vim.system({ 'curl', '-sS', '--globoff', '-K', '-', '-X', 'DELETE', svc.url .. '/api/experimental/mcp/pairup?' .. loc_query() },
      { stdin = curl_config() }):wait(3000)
  end
  if sse then pcall(function() sse:kill('sigterm') end) end
  require('pairup.mcp').close()
  S.started, ready = false, false
end

function M.running() return S.started and sse ~= nil end

return M
