-- Registry of running neovims (so `pairup handoff` can reuse one open in the repo).
-- One JSON file per instance in $XDG_RUNTIME_DIR/pairup/.
local M = {}
local path, data

local function dir()
  local base = vim.env.XDG_RUNTIME_DIR or ('/tmp/pairup-' .. (vim.env.USER or 'user'))
  local d = base .. '/pairup'
  vim.fn.mkdir(d, 'p')
  return d
end

local function write()
  if not path then return end
  local f = io.open(path, 'w')
  if f then
    f:write(vim.json.encode(data))
    f:close()
  end
end

function M.register()
  if path or vim.g.pairup_no_register or vim.v.servername == '' then return end
  path = dir() .. '/nvim-' .. vim.fn.getpid() .. '.json'
  data = {
    pid = vim.fn.getpid(), server = vim.v.servername, cwd = vim.fn.getcwd(), busy = false,
    herdr_pane = vim.env.HERDR_PANE_ID, tmux_pane = vim.env.TMUX_PANE,
  }
  write()
  local g = vim.api.nvim_create_augroup('pairup_instance', { clear = true })
  vim.api.nvim_create_autocmd('DirChanged', {
    group = g, callback = function() data.cwd = vim.fn.getcwd(-1, -1); write() end,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = g, callback = function() if path then os.remove(path) end end,
  })
end

function M.update(t)
  if not data then return end
  data = vim.tbl_extend('force', data, t)
  write()
end

--- Entry point for `nvim --server … --remote-expr`: start a handoff in this nvim.
function M.remote_start(id)
  vim.schedule(function()
    local ok, err = pcall(require('pairup').start, id)
    if not ok then vim.notify('pairup: ' .. tostring(err), vim.log.levels.ERROR) end
  end)
  return 'ok'
end

return M
