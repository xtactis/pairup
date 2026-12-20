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
local streamed = {}   -- api message id -> true when its text was streamed live
M.handlers = {}       -- set by init: pre_tool, post_tool, on_turn_end
M.deferred_tools = true -- MCP tools must be loaded with ToolSearch
M.post_notes = true     -- notes can be attached to tool results (PostToolUse)

-- The read-only research subagent the implementer may spawn.
M.researcher = {
  description = 'Read-only research helper: reads docs and source, searches the web, runs small '
      .. 'experiments in a scratch directory, and reports findings. It cannot change the project.',
  prompt = 'You are a research helper for an implementer who is coding live in the user\'s editor. '
      .. 'Never modify the project: no edits, no file writes, no shell commands that change files in '
      .. 'the repository. For experiments, make a scratch directory with `mktemp -d` and work only '
      .. 'there. Read docs and source, search the web, run small experiments, then report concise '
      .. 'findings: file:line references, and the exact commands and outputs that matter.',
  tools = { 'Bash', 'Read', 'Grep', 'Glob', 'WebSearch', 'WebFetch' },
}

local function classify(input)
  local name = input.tool_name or ''
  local tin = input.tool_input or {}
  local p = name:match('^mcp__pairup__(.+)$')
  local kind = 'other'
  if p == 'say' then kind = 'say'
  elseif p == 'edit' or p == 'write' or name == 'Bash' then kind = 'mutating'
  elseif name == 'ToolSearch' then kind = 'meta' end
  local info = { id = input.tool_use_id, name = name, kind = kind, bash = name == 'Bash',
    subagent = input.agent_id ~= nil, agent_type = input.agent_type }
  if not info.subagent then
    -- the implementer works through the editor; only researchers read directly
    if name == 'Read' and S.mode ~= 'tour' then
      info.redirect = 'In pairup mode, read files with ' .. prompt.tool('read')
          .. ' so the user sees them (or have the researcher subagent dig through files for you).'
    elseif (name == 'Agent' or name == 'Task') and tin.subagent_type ~= 'researcher' then
      info.redirect = 'In pairup mode the only subagent available is the read-only researcher '
          .. '(subagent_type "researcher"). Code changes are yours, through the pairup tools.'
    end
  end
  return info
end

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

-- Display -------------------------------------------------------------------
local function short(s, n)
  s = tostring(s or ''):gsub('\n', ' ⏎ ')
  return #s > n and (s:sub(1, n) .. '…') or s
end

local function show_tool_use(block, sub)
  tool_names[block.id] = block.name
  local name, inp = block.name, block.input or {}
  if name:match('^mcp__pairup__') or name == 'ToolSearch' then return end
  if sub then
    local what = inp.command or inp.file_path or inp.pattern or inp.query or inp.url or vim.json.encode(inp)
    return ui.event('  🔎', name .. ' ' .. short(what, 140), 'PairupTool')
  end
  if name == 'Agent' or name == 'Task' then
    return ui.event('🔎', 'researcher: ' .. short(inp.description or inp.prompt, 200), 'PairupActive')
  end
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
      require('pairup.mcp').handle(r.message or {}, function(m)
        -- notifications get a placeholder so the control request is acknowledged
        respond(rid, { mcp_response = m or { jsonrpc = '2.0', id = 0, result = vim.empty_dict() } })
      end)
    elseif r.subtype == 'hook_callback' then
      local input = r.input or {}
      if r.callback_id == 'pairup_post' then
        local note = M.handlers.post_tool(classify(input))
        respond(rid, note and { hookSpecificOutput = { hookEventName = 'PostToolUse', additionalContext = note } }
          or vim.empty_dict())
      else
        M.handlers.pre_tool(classify(input), function(d)
          if d.allow then return respond(rid, vim.empty_dict()) end
          respond(rid, { hookSpecificOutput = {
            hookEventName = 'PreToolUse', permissionDecision = 'deny', permissionDecisionReason = d.deny,
          } })
        end)
      end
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
  elseif t == 'stream_event' then
    if o.parent_tool_use_id then return end
    local e = o.event or {}
    if e.type == 'content_block_start' and (e.content_block or {}).type == 'text' then
      streamed[o.api_message_id or ''] = true
      ui.stream_start()
    elseif e.type == 'content_block_delta' and (e.delta or {}).type == 'text_delta' then
      ui.stream_delta(e.delta.text or '')
    elseif e.type == 'content_block_stop' then
      ui.stream_end()
    end
  elseif t == 'system' and o.subtype == 'background_tasks_changed' then
    S.subagents = #(o.tasks or {})
    ui.render()
  elseif t == 'system' and o.subtype == 'task_started' then
    tool_names['task:' .. (o.task_id or '')] = o.description
  elseif t == 'system' and o.subtype == 'task_notification' then
    local desc = tool_names['task:' .. (o.task_id or '')] or o.description or ''
    ui.event('🔎', ('researcher %s: %s'):format(o.status or 'done', short(desc, 160)), 'PairupActive')
  elseif t == 'assistant' then
    if o.parent_tool_use_id then
      -- a researcher at work: show its tool calls, not its prose
      for _, b in ipairs((o.message or {}).content or {}) do
        if b.type == 'tool_use' then show_tool_use(b, true) end
      end
      return
    end
    local msg = o.message or {}
    if msg.model then S.model_actual = msg.model end
    for _, b in ipairs(msg.content or {}) do
      if b.type == 'text' then ui.narrate(b.text, streamed[msg.id or ''])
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
    '--include-partial-messages',
    '--resume', S.session, '--fork-session',
    '--permission-prompt-tool', 'stdio',
    '--mcp-config', vim.json.encode({ mcpServers = { pairup = { type = 'sdk', name = 'pairup' } } }),
    '--allowedTools', 'mcp__pairup',
    '--disallowedTools', 'Edit,Write,NotebookEdit',
    '--agents', vim.json.encode({ researcher = M.researcher }),
    '--append-system-prompt', prompt.system(),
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
    hooks = {
      PreToolUse = { { matcher = vim.NIL, hookCallbackIds = { 'pairup_pre' }, timeout = 86400 } },
      PostToolUse = { { matcher = vim.NIL, hookCallbackIds = { 'pairup_post' }, timeout = 600 } },
    },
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

function M.list_models(cb)
  cb({ 'opus', 'sonnet', 'haiku', 'fable', 'claude-opus-5-5', 'claude-sonnet-5-5', 'claude-haiku-5-5', 'claude-fable-5-2' })
end

return M
