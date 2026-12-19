-- Claude Code adapter: runs `claude -p` headless with the stream-json control
-- protocol. Neovim answers everything over that one pipe: the pairup MCP tools
-- (an in-process "sdk" MCP server), permission prompts and PreToolUse hooks.
local S = require('pairup.state')
local U = require('pairup.util')
local ui = require('pairup.ui')
local prompt = require('pairup.prompt')

local M = {}
local proc, partial = nil, ''
local reqn = 0
local tool_names = {} -- tool_use_id -> name
M.handlers = {}       -- set by init: pre_tool(input, respond), on_turn_end()

local function send(obj)
  if not proc then return end
  local ok, err = pcall(proc.write, proc, vim.json.encode(obj) .. '\n')
  if not ok then U.log('write failed: ' .. tostring(err)) end
end

local function respond(request_id, response)
  send({ type = 'control_response', response = { subtype = 'success', request_id = request_id, response = response } })
end

local function control(subtype, extra)
  reqn = reqn + 1
  local req = vim.tbl_extend('force', { subtype = subtype }, extra or {})
  send({ type = 'control_request', request_id = 'pairup-' .. reqn, request = req })
end

-- MCP JSON-RPC over the control channel ------------------------------------
local function mcp(msg, reply)
  local id, method = msg.id, msg.method
  local function result(r) reply({ jsonrpc = '2.0', id = id, result = r }) end
  if method == 'initialize' then
    result({
      protocolVersion = (msg.params or {}).protocolVersion or '2025-06-18',
      capabilities = { tools = vim.empty_dict() },
      serverInfo = { name = 'pairup', version = '0.1' },
    })
  elseif method == 'tools/list' then
    result({ tools = require('pairup.tools').defs })
  elseif method == 'tools/call' then
    local p = msg.params or {}
    local answered = false
    require('pairup.tools').call(p.name, p.arguments, function(text, is_error)
      if answered then return end
      answered = true
      result({ content = { { type = 'text', text = text } }, isError = is_error or false })
    end)
  elseif id == nil then
    reply({ jsonrpc = '2.0', id = 0, result = vim.empty_dict() }) -- notification: just ack the control request
  else
    result(vim.empty_dict())
  end
end

-- Display -------------------------------------------------------------------
local function short(s, n)
  s = tostring(s or ''):gsub('\n', ' ⏎ ')
  return #s > n and (s:sub(1, n) .. '…') or s
end

local function show_tool_use(block)
  tool_names[block.id] = block.name
  local name, inp = block.name, block.input or {}
  if name:match('^mcp__pairup__') or name == 'ToolSearch' then return end
  if name == 'Bash' then
    ui.event('$', short(inp.command, 300), 'PairupTool')
  else
    ui.event('▸', name .. ' ' .. short(vim.json.encode(inp), 160), 'PairupTool')
  end
end

local function content_text(c)
  if type(c) == 'string' then return c end
  local t = {}
  for _, b in ipairs(c or {}) do if b.type == 'text' then t[#t + 1] = b.text end end
  return table.concat(t, '\n')
end

local function show_tool_result(block)
  local name = tool_names[block.tool_use_id]
  if name ~= 'Bash' then return end
  local lines = U.split_lines(vim.trim(content_text(block.content)))
  local shown = vim.list_slice(lines, math.max(1, #lines - 3), #lines)
  if #lines > #shown then table.insert(shown, 1, ('… %d lines'):format(#lines - #shown)) end
  if #shown > 0 and shown[#shown] ~= '' then
    ui.event(block.is_error and '✗' or '›', table.concat(shown, '\n'), block.is_error and 'PairupWarn' or 'PairupTool')
  end
end

-- Inbound messages ----------------------------------------------------------
local function on_message(o)
  local t = o.type
  if t == 'control_request' then
    local r, rid = o.request or {}, o.request_id
    if r.subtype == 'mcp_message' then
      mcp(r.message or {}, function(m) respond(rid, { mcp_response = m }) end)
    elseif r.subtype == 'hook_callback' then
      M.handlers.pre_tool(r.input or {}, function(out) respond(rid, out) end)
    elseif r.subtype == 'can_use_tool' then
      require('pairup.approve').request(r, function(resp) respond(rid, resp) end)
    else
      send({ type = 'control_response', response = { subtype = 'error', request_id = rid, error = 'unsupported: ' .. tostring(r.subtype) } })
    end
  elseif t == 'system' and o.subtype == 'init' then
    S.fork_id = o.session_id
    S.model_actual = o.model
    ui.event('●', ('agent started (session %s, %s)'):format(o.session_id, o.model or '?'), 'PairupTitle')
    ui.render()
  elseif t == 'assistant' then
    if o.parent_tool_use_id and o.parent_tool_use_id ~= vim.NIL then return end
    local msg = o.message or {}
    if msg.model then S.model_actual = msg.model end
    for _, b in ipairs(msg.content or {}) do
      if b.type == 'text' then ui.narrate(b.text)
      elseif b.type == 'tool_use' then show_tool_use(b) end
    end
  elseif t == 'user' then
    local msg = o.message or {}
    if type(msg.content) == 'table' then
      for _, b in ipairs(msg.content) do
        if b.type == 'tool_result' then show_tool_result(b) end
      end
    end
  elseif t == 'result' then
    S.busy = false
    if type(o.total_cost_usd) == 'number' then S.cost = S.cost + o.total_cost_usd end
    ui.event('■', ('turn finished (%s)'):format(o.subtype or '?'), 'PairupTitle')
    ui.render()
    M.handlers.on_turn_end()
  end
end

local function on_stdout(_, data)
  if not data then return end
  partial = partial .. data
  while true do
    local nl = partial:find('\n', 1, true)
    if not nl then break end
    local line = partial:sub(1, nl - 1)
    partial = partial:sub(nl + 1)
    if line ~= '' then
      vim.schedule(function()
        local ok, o = pcall(vim.json.decode, line, { luanil = { object = true } })
        if not ok then return U.log('bad json: ' .. line:sub(1, 200)) end
        local ok2, err = pcall(on_message, o)
        if not ok2 then U.log('handler error: ' .. tostring(err)) end
      end)
    end
  end
end

-- Lifecycle -----------------------------------------------------------------
function M.start()
  if proc then return end
  local args = {
    vim.g.pairup_claude_bin or 'claude', '-p',
    '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose',
    '--resume', S.session, '--fork-session',
    '--permission-prompt-tool', 'stdio',
    '--mcp-config', vim.json.encode({ mcpServers = { pairup = { type = 'sdk', name = 'pairup' } } }),
    '--allowedTools', 'mcp__pairup',
    '--disallowedTools', 'Read,Edit,Write,NotebookEdit,Task',
    '--append-system-prompt', prompt.system,
    -- a resumed session otherwise replays its recorded system prompt and drops ours
    '--system-prompt-snapshot', 'off',
  }
  if S.model then vim.list_extend(args, { '--model', S.model }) end
  U.log('starting: ' .. table.concat(args, ' '):sub(1, 400))
  partial = ''
  local ok, p = pcall(vim.system, args, {
    cwd = S.cwd, stdin = true, text = true,
    env = { MCP_TOOL_TIMEOUT = '86400000' },
    stdout = on_stdout,
    stderr = function(_, d) if d then U.log('stderr: ' .. d) end end,
  }, function(res)
    vim.schedule(function()
      proc = nil
      S.started, S.busy = false, false
      ui.event('●', ('agent exited (code %s)'):format(res.code), res.code == 0 and 'PairupTitle' or 'PairupWarn')
      ui.render()
    end)
  end)
  if not ok then
    ui.notify('failed to start claude: ' .. tostring(p), vim.log.levels.ERROR)
    return false
  end
  proc = p
  S.started = true
  control('initialize', {
    hooks = { PreToolUse = { { matcher = vim.NIL, hookCallbackIds = { 'pairup_gate' }, timeout = 86400 } } },
  })
  return true
end

function M.send_user(text)
  S.busy = true
  send({ type = 'user', message = { role = 'user', content = text } })
  ui.render()
end

function M.set_model(model)
  control('set_model', { model = model })
end

function M.interrupt()
  control('interrupt')
end

function M.stop()
  if proc then
    pcall(function() proc:write(nil) end)
    pcall(function() proc:kill('sigterm') end)
  end
end

function M.running() return proc ~= nil end

return M
