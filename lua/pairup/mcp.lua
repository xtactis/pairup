-- MCP JSON-RPC handling for the pairup tools, shared by all adapters.
-- Claude Code relays it over its control channel; opencode reaches it through
-- bin/pairup-mcp-bridge and the unix socket served here.
local U = require('pairup.util')
local M = {}

--- Handle one JSON-RPC message. reply(response) is called once for requests;
--- reply(nil) for notifications (which need no response).
function M.handle(msg, reply)
  local id, method = msg.id, msg.method
  local function result(r) reply({ jsonrpc = '2.0', id = id, result = r }) end
  if method == 'initialize' then
    result({
      protocolVersion = (msg.params or {}).protocolVersion or '2025-06-18',
      capabilities = { tools = vim.empty_dict() },
      serverInfo = { name = 'pairup', version = '0.2' },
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
    reply(nil)
  else
    result(vim.empty_dict())
  end
end

-- Unix-socket server (one JSON-RPC message per line) ---------------------------
local server, sock_path

function M.serve()
  if server then return sock_path end
  local base = vim.env.XDG_RUNTIME_DIR or ('/tmp/pairup-' .. (vim.env.USER or 'user'))
  vim.fn.mkdir(base .. '/pairup', 'p')
  sock_path = ('%s/pairup/mcp-%d.sock'):format(base, vim.fn.getpid())
  os.remove(sock_path)
  server = vim.uv.new_pipe(false)
  assert(server:bind(sock_path))
  server:listen(16, function(err)
    if err then return U.log('mcp listen: ' .. err) end
    local client = vim.uv.new_pipe(false)
    server:accept(client)
    local partial = ''
    client:read_start(function(rerr, data)
      if rerr or not data then
        client:close()
        return
      end
      partial = partial .. data
      while true do
        local nl = partial:find('\n', 1, true)
        if not nl then break end
        local line = partial:sub(1, nl - 1)
        partial = partial:sub(nl + 1)
        if line ~= '' then
          vim.schedule(function()
            local ok, msg = pcall(vim.json.decode, line, { luanil = { object = true } })
            if not ok then return U.log('mcp bad json: ' .. line:sub(1, 200)) end
            M.handle(msg, function(resp)
              if resp and not client:is_closing() then client:write(vim.json.encode(resp) .. '\n') end
            end)
          end)
        end
      end
    end)
  end)
  return sock_path
end

function M.close()
  if server then
    server:close()
    server = nil
    os.remove(sock_path)
  end
end

return M
