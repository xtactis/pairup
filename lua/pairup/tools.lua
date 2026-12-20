-- The agent's toolset, served over MCP. Each tool answers via reply(text, is_error).
local S = require('pairup.state')
local U = require('pairup.util')
local ui = require('pairup.ui')
local layout = require('pairup.layout')
local typer = require('pairup.typer')
local prompt = require('pairup.prompt')
local api = vim.api

local M = {}

local str = { type = 'string' }
local int = { type = 'integer' }

M.defs = {
  {
    name = 'plan',
    description = 'Set or extend the plan shown in the user\'s plan panel. Implement mode: call this '
        .. 'before writing code; each item is one step and lists the files you expect to touch '
        .. '(paths relative to the project root, or absolute); edits to files outside the plan are '
        .. 'flagged to the user. Tour mode: the outline of the tour, one item per stop or group of '
        .. 'stops, with the files it shows.',
    inputSchema = {
      type = 'object',
      properties = {
        items = {
          type = 'array',
          items = {
            type = 'object',
            properties = {
              id = { type = 'string', description = 'Optional stable id; defaults to its position.' },
              title = str,
              files = { type = 'array', items = str },
            },
            required = { 'title', 'files' },
          },
        },
        mode = { type = 'string', enum = { 'replace', 'append' }, description = 'Default: replace.' },
      },
      required = { 'items' },
    },
  },
  {
    name = 'check',
    description = 'Update the status of a plan item (active when you start it, done when finished).',
    inputSchema = {
      type = 'object',
      properties = {
        id = str,
        status = { type = 'string', enum = { 'pending', 'active', 'done', 'dropped' } },
        note = { type = 'string', description = 'Optional one-line note shown to the user.' },
      },
      required = { 'id', 'status' },
    },
  },
  {
    name = 'read',
    description = 'Read a file. It opens in a reference split on the user\'s screen with the focus '
        .. 'range highlighted. Returns numbered lines (cat -n format). Reads the editor buffer, so '
        .. 'it includes any unsaved changes the user made.',
    inputSchema = {
      type = 'object',
      properties = {
        path = str,
        offset = { type = 'integer', description = 'First line to return (1-based). Default 1.' },
        limit = { type = 'integer', description = 'Number of lines to return. Default 2000.' },
        focus_start = { type = 'integer', description = 'First line of the segment that matters.' },
        focus_end = int,
        why = { type = 'string', description = 'A few words on why you are reading this, shown to the user.' },
        pin = { type = 'boolean', description = 'Keep this split on screen (e.g. an interface you are coding against).' },
      },
      required = { 'path' },
    },
  },
  {
    name = 'edit',
    description = 'Replace old_string with new_string in a file; the change is typed out live in '
        .. 'the user\'s editor and saved when done. old_string must match exactly (including '
        .. 'whitespace) and be unique unless replace_all is set. Keep each edit one coherent change.',
    inputSchema = {
      type = 'object',
      properties = {
        path = str,
        old_string = str,
        new_string = str,
        replace_all = { type = 'boolean' },
      },
      required = { 'path', 'old_string', 'new_string' },
    },
  },
  {
    name = 'write',
    description = 'Create a file (or replace its whole content); typed out live and saved. Prefer '
        .. 'edit for existing files.',
    inputSchema = {
      type = 'object',
      properties = { path = str, content = str },
      required = { 'path', 'content' },
    },
  },
  {
    name = 'log_decision',
    description = 'Record a decision you made while implementing that was not settled in the '
        .. 'design: a workaround for a blocker, an API choice, a deviation, a trade-off.',
    inputSchema = {
      type = 'object',
      properties = {
        decision = str,
        why = str,
        alternatives = { type = 'string', description = 'What else you considered, briefly.' },
      },
      required = { 'decision', 'why' },
    },
  },
  {
    name = 'diagram',
    description = 'Tour mode: draw a box-and-arrow diagram of the code being explained (components, '
        .. 'functions, data stores, external services; arrows for calls or data flow). It is laid out '
        .. 'automatically, top to bottom, and stays on screen beside the code; the box for the current '
        .. 'stop is highlighted. Keep it to about 4-12 nodes with short labels. Calling it again '
        .. 'replaces the diagram.',
    inputSchema = {
      type = 'object',
      properties = {
        title = str,
        nodes = {
          type = 'array',
          items = {
            type = 'object',
            properties = {
              id = { type = 'string', description = 'Short id, used by show(node=...).' },
              label = { type = 'string', description = 'What it is, a few words.' },
              detail = { type = 'string', description = 'Optional dim second line, e.g. the file or function.' },
            },
            required = { 'id', 'label' },
          },
        },
        edges = {
          type = 'array',
          items = {
            type = 'object',
            properties = {
              from = str, to = str,
              label = { type = 'string', description = 'Optional, one or two words (e.g. "on error").' },
            },
            required = { 'from', 'to' },
          },
        },
      },
      required = { 'nodes', 'edges' },
    },
  },
  {
    name = 'show',
    description = 'Tour mode: take the user to one stop of the tour. Opens the file with lines '
        .. 'start_line..end_line highlighted, shows your explanation beside it, highlights the diagram '
        .. 'node and marks the outline item. Then WAITS while the user reads: it returns when they press '
        .. 'next (go on to the next stop) or ask a question (answer it with say).',
    inputSchema = {
      type = 'object',
      properties = {
        path = str,
        start_line = int,
        end_line = int,
        title = { type = 'string', description = 'Short name for this stop.' },
        explanation = { type = 'string', description = 'What this code does, why it matters in the bigger '
            .. 'picture and how it connects to the previous stop. Markdown; refer to names and lines.' },
        node = { type = 'string', description = 'Id of the diagram node this stop is about.' },
        item = { type = 'string', description = 'Id of the outline (plan) item this stop belongs to.' },
      },
      required = { 'path', 'start_line', 'end_line', 'explanation' },
    },
  },
  {
    name = 'say',
    description = 'Talk to the user in the chat window: answer them after they interrupted you, or '
        .. 'ask a question you need decided. Blocks ALL work until they reply; returns their reply, or '
        .. 'a note that they want you to continue. Never use it for status updates; narrate those.',
    inputSchema = {
      type = 'object',
      properties = { message = str },
      required = { 'message' },
    },
  },
}

local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

local function count_nl(s)
  local _, n = s:gsub('\n', '')
  return n
end

local function decisions_file()
  local d = S.state_dir() .. '/sessions/' .. (S.fork_id or S.session or 'unknown')
  vim.fn.mkdir(d, 'p')
  return d .. '/decisions.md'
end
M.decisions_file = decisions_file

local function save(buf, path)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local ok, err = pcall(api.nvim_buf_call, buf, function() vim.cmd('silent noautocmd write!') end)
  return ok, err
end

local function trail(path, kind, lnum)
  table.insert(S.trail, { path = path, kind = kind, lnum = lnum or 1 })
end

-- An edit interrupted by the user: if the agent re-issues the same edit after the
-- chat, the part the user already watched is replayed instantly.
local interrupted = nil

local function ops_key(path, ops)
  local parts = { path }
  for _, op in ipairs(ops) do parts[#parts + 1] = op.off .. ':' .. op.del .. '\0' .. op.ins end
  return table.concat(parts, '\1')
end

-- Type `ops` into `path`; shared by edit and write.
local function type_into(path, win, buf, ops, reply, verb)
  if #ops == 0 then return reply('No change: the new text is identical to the old.') end
  local key = ops_key(path, ops)
  local fast = interrupted and interrupted.key == key and interrupted.typed or 0
  interrupted = nil
  local added, removed = 0, 0
  for _, op in ipairs(ops) do
    added, removed = added + count_nl(op.ins), removed + count_nl(op.del)
  end
  local rel = U.relpath(path)
  local first_row
  typer.start({
    buf = buf, base = 0, ops = ops, fast = fast,
    follow = function(r, c)
      first_row = first_row or r
      layout.follow(win, buf, r, c)
    end,
    on_done = function(res)
      -- whatever the agent did to the buffer is known to it; don't report it as the user's
      require('pairup.tracker').baseline(buf)
      if res.ok then
        local ok, err = save(buf, path)
        if not ok then return reply('Typed, but saving failed: ' .. tostring(err), true) end
        S.touched[path] = true
        trail(path, 'edit', (first_row or 0) + 1)
        local off = not ui.in_plan(rel)
        ui.event('✎', ('%s %s  +%d −%d%s'):format(verb, rel, added, removed, off and '  ⚠ off-plan' or ''),
          off and 'PairupWarn' or 'PairupEdit')
        ui.render()
        local msg = ('%s %s (typed and saved).'):format(verb == 'created' and 'Created' or 'Edited', rel)
        if off then
          msg = msg .. ' Note: this file is not in the plan; if that is intended, append it to the plan with a one-line reason.'
        end
        reply(msg)
      elseif res.reason == 'interrupted' then
        interrupted = { key = key, typed = res.typed }
        ui.event('⏹', 'edit of ' .. rel .. ' interrupted, rolled back', 'PairupWarn')
        reply(prompt.edit_interrupted(res.message or '', res.typed, res.total))
      elseif res.reason == 'user_modified' then
        ui.event('⚠', 'you modified ' .. rel .. ' mid-edit; edit stopped (unsaved)', 'PairupWarn')
        reply(('The user modified %s while you were typing, so your edit stopped partway (%d of %d '
          .. 'characters) and was NOT saved. The buffer is now partially edited. Re-read the file '
          .. 'with ' .. prompt.tool('read') .. ' before continuing.'):format(rel, res.typed, res.total), true)
      else
        reply(('Edit failed (%s%s). Re-read the file and try again.'):format(res.reason,
          res.message and (': ' .. res.message) or ''), true)
      end
    end,
  })
end

M.impl = {}

function M.impl.plan(a, reply)
  local items = {}
  for i, it in ipairs(a.items or {}) do
    items[#items + 1] = { id = it.id or tostring(i), title = it.title or '?', files = it.files or {}, status = 'pending' }
  end
  if a.mode == 'append' then
    local n = #S.plan
    for i, it in ipairs(items) do
      if not (a.items[i] or {}).id then it.id = tostring(n + i) end
      table.insert(S.plan, it)
    end
  else
    S.plan = items
  end
  ui.event('☰', ('plan %s: %d items'):format(a.mode == 'append' and 'extended' or 'set', #items), 'PairupTitle')
  ui.render()
  layout.fit()
  local out = { 'Plan is on the user\'s screen:' }
  for _, it in ipairs(S.plan) do out[#out + 1] = ('%s. [%s] %s'):format(it.id, it.status, it.title) end
  reply(table.concat(out, '\n'))
end

function M.impl.check(a, reply)
  for _, it in ipairs(S.plan) do
    if it.id == a.id then
      it.status = a.status
      ui.event(a.status == 'done' and '✔' or a.status == 'active' and '▶' or '·',
        it.title .. (a.note and ('  — ' .. a.note) or ''), a.status == 'active' and 'PairupActive' or 'PairupTool')
      ui.render()
      return reply(('Item %s is now %s.'):format(a.id, a.status))
    end
  end
  reply('No plan item with id ' .. tostring(a.id), true)
end

function M.impl.read(a, reply)
  local path = U.abspath(a.path)
  if not path then return reply('path is required', true) end
  local st = vim.uv.fs_stat(path)
  if st and st.type == 'directory' then return reply(path .. ' is a directory; list it with Bash (ls).', true) end
  if not st and vim.fn.bufexists(path) == 0 then return reply('File does not exist: ' .. path, true) end
  local buf = U.file_buf(path)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local offset = math.max(1, tonumber(a.offset) or 1)
  local limit = tonumber(a.limit) or 2000
  local last = math.min(#lines, offset + limit - 1)
  local out = {}
  for i = offset, last do
    local l = lines[i]
    if #l > 2000 then l = l:sub(1, 2000) .. '… [truncated]' end
    out[#out + 1] = ('%6d\t%s'):format(i, l)
  end
  local fs = tonumber(a.focus_start)
  local fe = tonumber(a.focus_end) or fs
  layout.show_ref(path, fs or offset, fs, fe, a.why, a.pin)
  trail(path, 'read', fs or offset)
  local rel = U.relpath(path)
  ui.event('📖', rel .. (fs and (':' .. fs .. (fe and fe ~= fs and ('-' .. fe) or '')) or '')
    .. (a.why and ('  — ' .. a.why) or ''), 'PairupTool')
  if #lines == 1 and lines[1] == '' then return reply('<file is empty>') end
  local text = table.concat(out, '\n')
  if last < #lines then text = text .. ('\n… (%d more lines; use offset/limit)'):format(#lines - last) end
  reply(text)
end

function M.impl.edit(a, reply)
  local path = U.abspath(a.path)
  if not path then return reply('path is required', true) end
  if not exists(path) and vim.fn.bufexists(path) == 0 then
    return reply('File does not exist: ' .. path .. '. Use write to create it.', true)
  end
  local old, new = a.old_string or '', a.new_string or ''
  if old == '' then return reply('old_string must not be empty (use write for new files).', true) end
  if old == new then return reply('old_string and new_string are identical.', true) end
  local win, buf = layout.show_main(path)
  local text = U.buf_text(buf)
  local occ, init = {}, 1
  while true do
    local s = text:find(old, init, true)
    if not s then break end
    occ[#occ + 1] = s - 1
    init = s + #old
  end
  if #occ == 0 then
    return reply('old_string was not found in ' .. U.relpath(path) .. ' (the editor buffer is the '
      .. 'source of truth; the user may have changed it). Re-read the file and try again.', true)
  end
  if #occ > 1 and not a.replace_all then
    return reply(('old_string matches %d times in %s; include more context to make it unique, or '
      .. 'set replace_all.'):format(#occ, U.relpath(path)), true)
  end
  local sub, ops = typer.diff_ops(old, new), {}
  for _, p in ipairs(occ) do
    for _, op in ipairs(sub) do ops[#ops + 1] = { off = p + op.off, del = op.del, ins = op.ins } end
  end
  type_into(path, win, buf, ops, reply, 'edited')
end

function M.impl.write(a, reply)
  local path = U.abspath(a.path)
  if not path then return reply('path is required', true) end
  local content = a.content or ''
  if content:sub(-1) == '\n' then content = content:sub(1, -2) end -- the buffer's last line gets its EOL on write
  local existed = exists(path)
  local win, buf = layout.show_main(path)
  local ops = typer.diff_ops(U.buf_text(buf), content)
  if #ops == 0 and not existed then
    local ok, err = save(buf, path)
    S.touched[path] = true
    ui.render()
    return reply(ok and ('Created empty file ' .. U.relpath(path)) or tostring(err), not ok)
  end
  type_into(path, win, buf, ops, reply, existed and 'rewrote' or 'created')
end

function M.impl.log_decision(a, reply)
  local f = decisions_file()
  local fh = io.open(f, 'a')
  if fh then
    fh:write(('- **%s** — %s%s\n'):format(a.decision or '?', a.why or '',
      a.alternatives and (' _(considered: ' .. a.alternatives .. ')_') or ''))
    fh:close()
  end
  ui.event('◆', 'decision: ' .. (a.decision or '') .. '\n' .. (a.why or ''), 'PairupDecision')
  reply('Logged to ' .. f)
end

function M.impl.diagram(a, reply)
  local d, err = require('pairup.tour').set_diagram(a)
  if not d then return reply('Diagram not drawn: ' .. err, true) end
  ui.event('◇', ('diagram: %s (%d nodes)'):format(a.title or 'untitled', #(a.nodes or {})), 'PairupTitle')
  local ids = {}
  for _, n in ipairs(a.nodes or {}) do ids[#ids + 1] = tostring(n.id) end
  reply(('Diagram is on screen (%dx%d). Node ids for show(node=...): %s'):format(d.width, d.height, table.concat(ids, ', ')))
end

function M.impl.show(a, reply)
  require('pairup.tour').show(a, reply)
end

function M.impl.say(a, reply)
  local chat = require('pairup.chat')
  S.playing = false
  S.chatting = true
  S.answering = false -- answered; waiting for the user again
  chat.append('agent', a.message or '')
  ui.event('💬', a.message or '', 'PairupAgent')
  S.chat_waiter = function(msg) reply(msg) end
  ui.render()
  chat.open()
end

--- Dispatch one MCP tools/call.
function M.call(name, args, reply)
  local f = M.impl[name]
  if not f then return reply('Unknown tool ' .. tostring(name), true) end
  local ok, err = pcall(f, args or {}, reply)
  if not ok then
    U.log('tool ' .. name .. ' error: ' .. tostring(err))
    reply('Internal error in pairup tool ' .. name .. ': ' .. tostring(err), true)
  end
end

return M
