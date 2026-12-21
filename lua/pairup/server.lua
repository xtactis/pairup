-- The editor end of pairup: a unix socket that `pairup mcp` (started by the
-- agent harness) connects to, plus a registry file so it can find this editor.
-- One JSON message per line: {id, method, params} -> {id, result} | {id, error}.
local U = require('pairup.util')
local M = {}

local server, sock_path, info_path
M.handlers = {} -- method -> function(params, respond(result, err), conn)
M.on_disconnect = function(_) end

--- Same resolution as `pairup mcp`: PAIRUP_SOCKET_DIR, $XDG_RUNTIME_DIR/pairup, /tmp/pairup-$USER.
function M.dir()
  local d = vim.g.pairup_socket_dir or vim.env.PAIRUP_SOCKET_DIR
  if d and d ~= '' then return vim.fs.normalize(d) end
  if vim.env.XDG_RUNTIME_DIR and vim.env.XDG_RUNTIME_DIR ~= '' then return vim.env.XDG_RUNTIME_DIR .. '/pairup' end
  return '/tmp/pairup-' .. (vim.env.USER or tostring(vim.uv.getuid()))
end

local function tab()
  if vim.env.HERDR_TAB_ID and vim.env.HERDR_TAB_ID ~= '' then return 'herdr:' .. vim.env.HERDR_TAB_ID end
  if vim.env.TMUX_PANE and vim.env.TMUX_PANE ~= '' then
    local r = vim.system({ 'tmux', 'display-message', '-p', '-t', vim.env.TMUX_PANE, '#{window_id}' }, { text = true }):wait(3000)
    if r.code == 0 and vim.trim(r.stdout or '') ~= '' then return 'tmux:' .. vim.trim(r.stdout) end
  end
  return nil
end

local data = {}

local function write_info()
  if not info_path then return end
  local f = io.open(info_path .. '.tmp', 'w')
  if not f then return end
  f:write(vim.json.encode(data))
  f:close()
  os.rename(info_path .. '.tmp', info_path)
end

--- What `pairup mcp` sees when it pings this editor.
function M.info() return data end

function M.set(t)
  data = vim.tbl_extend('force', data, t)
  write_info()
end

local function on_line(conn, line)
  local ok, msg = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
  if not ok or type(msg) ~= 'table' then return U.log('server: bad json: ' .. line:sub(1, 200)) end
  local answered = false
  local function respond(result, err)
    if answered or conn.pipe:is_closing() then return end
    answered = true
    local out = { id = msg.id }
    if err then out.error = { message = tostring(err) } else out.result = result == nil and vim.NIL or result end
    conn.pipe:write(vim.json.encode(out) .. '\n')
  end
  local h = M.handlers[msg.method]
  if not h then return respond(nil, 'unknown method ' .. tostring(msg.method)) end
  local okh, e = pcall(h, msg.params or {}, respond, conn)
  if not okh then
    U.log('server: ' .. tostring(msg.method) .. ': ' .. tostring(e))
    respond(nil, 'pairup (editor) error: ' .. tostring(e))
  end
end

function M.start()
  if server then return sock_path end
  local dir = M.dir()
  vim.fn.mkdir(dir, 'p', tonumber('700', 8))
  local pid = vim.fn.getpid()
  sock_path = ('%s/editor-%d.sock'):format(dir, pid)
  info_path = ('%s/editor-%d.json'):format(dir, pid)
  if #sock_path > 100 then
    -- unix socket paths are limited to ~108 bytes and libuv silently truncates longer ones
    vim.notify(('pairup: socket path too long (%d bytes): %s\nSet PAIRUP_SOCKET_DIR (or vim.g.pairup_socket_dir) to a shorter directory.')
      :format(#sock_path, sock_path), vim.log.levels.ERROR)
    sock_path, info_path = nil, nil
    return nil
  end
  os.remove(sock_path)
  server = vim.uv.new_pipe(false)
  local okb, err = server:bind(sock_path)
  if not okb then
    U.log('server: bind ' .. sock_path .. ': ' .. tostring(err))
    server:close()
    server = nil
    return nil
  end
  vim.uv.fs_chmod(sock_path, tonumber('600', 8))
  server:listen(16, function(lerr)
    if lerr then return U.log('server listen: ' .. lerr) end
    local pipe = vim.uv.new_pipe(false)
    server:accept(pipe)
    local conn = { pipe = pipe, sessions = {} }
    local partial = ''
    pipe:read_start(function(rerr, chunk)
      if rerr or not chunk then
        pipe:close()
        vim.schedule(function() M.on_disconnect(conn) end)
        return
      end
      partial = partial .. chunk
      while true do
        local nl = partial:find('\n', 1, true)
        if not nl then break end
        local line = partial:sub(1, nl - 1)
        partial = partial:sub(nl + 1)
        if line ~= '' then vim.schedule(function() on_line(conn, line) end) end
      end
    end)
  end)
  -- an agent started in this editor's :terminal pairs with this editor
  vim.env.PAIRUP_EDITOR = sock_path
  data = {
    kind = 'nvim', pid = pid, socket = sock_path, cwd = vim.fn.getcwd(-1, -1), tab = tab(), session = vim.NIL,
  }
  write_info()
  local g = vim.api.nvim_create_augroup('pairup_server', { clear = true })
  vim.api.nvim_create_autocmd('DirChanged', {
    group = g, callback = function() M.set({ cwd = vim.fn.getcwd(-1, -1) }) end,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', { group = g, callback = M.stop })
  return sock_path
end

function M.socket() return sock_path end

function M.stop()
  if server then
    server:close()
    server = nil
  end
  if sock_path then os.remove(sock_path) end
  if info_path then os.remove(info_path) end
end

-- Session files (written by `pairup mcp start`, claimed here with :Pairup <id>)
function M.session_path(id) return ('%s/session-%s.json'):format(M.dir(), id) end

function M.read_session(id)
  local f = io.open(M.session_path(id), 'r')
  if not f then return nil end
  local ok, d = pcall(vim.json.decode, f:read('*a'), { luanil = { object = true, array = true } })
  f:close()
  return ok and d or nil
end

function M.write_session(s)
  local p = M.session_path(s.id)
  local f = io.open(p .. '.nvim.tmp', 'w')
  if not f then return end
  f:write(vim.json.encode(s))
  f:close()
  os.rename(p .. '.nvim.tmp', p)
end

--- Sessions waiting for an editor (or whose editor is gone).
function M.open_sessions()
  local out = {}
  local dir = M.dir()
  if not vim.uv.fs_stat(dir) then return out end
  for name in vim.fs.dir(dir) do
    local id = name:match('^session%-(%w+)%.json$')
    if id then
      local s = M.read_session(id)
      local ed = s and s.editor
      local live = ed and ed ~= vim.NIL and ed ~= sock_path and vim.uv.fs_stat(ed) ~= nil
      if s and not live then out[#out + 1] = s end
    end
  end
  table.sort(out, function(a, b) return (a.created or 0) > (b.created or 0) end)
  return out
end

return M
