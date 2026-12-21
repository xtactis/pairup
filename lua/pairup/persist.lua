-- Keeps a copy of the session's view (outline, stops, diagram, activity, chat) next
-- to the session file, so an editor that restarts or reconnects picks up where it
-- was; and remembers which session this directory had, to re-attach it by itself.
local S = require('pairup.state')
local M = {}
local pending = false

local function server() return require('pairup.server') end

function M.path(id)
  return (server().session_path(id):gsub('%.json$', '.view.json'))
end

local function buf_lines(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then return {} end
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

function M.snapshot()
  local stops = {}
  for _, st in ipairs(S.stops) do
    stops[#stops + 1] = { path = st.path, s = st.s, e = st.e, title = st.title, text = st.text, node = st.node, review = st.review }
  end
  local touched = vim.empty_dict()
  for p, k in pairs(S.touched) do touched[p] = k end
  local chat_buf = vim.fn.bufnr('pairup://chat')
  return {
    version = 1, mode = S.mode, started = S.started, plan = S.plan, stops = stops, trail = S.trail, touched = touched,
    diagram = S.diagram and S.diagram.spec or vim.NIL,
    log = buf_lines(require('pairup.ui').log_buf()),
    chat = chat_buf ~= -1 and buf_lines(chat_buf) or {},
  }
end

local function write(path, data)
  local f = io.open(path .. '.tmp', 'w')
  if not f then return end
  f:write(vim.json.encode(data))
  f:close()
  os.rename(path .. '.tmp', path)
end

--- Save the view soon (coalesces bursts of updates).
function M.save_soon()
  if pending or not S.session or S.ended then return end
  pending = true
  vim.defer_fn(function()
    pending = false
    if not S.session or S.ended then return end
    local ok, err = pcall(write, M.path(S.session), M.snapshot())
    if not ok then require('pairup.util').log('persist: ' .. tostring(err)) end
  end, 300)
end

function M.load(id)
  local f = io.open(M.path(id), 'r')
  if not f then return nil end
  local ok, v = pcall(vim.json.decode, f:read('*a'), { luanil = { object = true, array = true } })
  f:close()
  return ok and type(v) == 'table' and v or nil
end

function M.remove(id)
  os.remove(M.path(id))
end

local function set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

--- Put a saved view back on screen (after attach set up the session).
function M.restore(v)
  local tour, ui, layout = require('pairup.tour'), require('pairup.ui'), require('pairup.layout')
  if v.mode == 'tour' or v.mode == 'implement' then S.mode = v.mode end
  S.plan = type(v.plan) == 'table' and v.plan or {}
  S.trail = type(v.trail) == 'table' and v.trail or {}
  S.touched = {}
  for p, k in pairs(type(v.touched) == 'table' and v.touched or {}) do S.touched[p] = k end
  S.stops = {}
  for _, st in ipairs(type(v.stops) == 'table' and v.stops or {}) do
    if st.review and st.review.status == 'deleted' then st.buf = tour.deleted_buf(st.path, st.review.old or '') end
    S.stops[#S.stops + 1] = st
  end
  S.started = v.started or S.started
  -- the agent's call that was waiting when the editor went away comes again: it replaces
  -- the restored copy of its stop instead of adding a second one
  S.resumed = true
  local t = layout.current()
  if t then layout.ensure_panels(t) end
  if type(v.log) == 'table' and #v.log > 0 then set_lines(ui.log_buf(), v.log) end
  if type(v.chat) == 'table' and #v.chat > 0 then set_lines(require('pairup.chat').log_buf(), v.chat) end
  if type(v.diagram) == 'table' then tour.set_diagram(v.diagram) end
  if #S.stops > 0 then tour.render_stop(#S.stops) end
  ui.event('↺', ('restored the session view (%d stops, %d plan items)'):format(#S.stops, #S.plan), 'PairupTitle')
end

-- which session each directory had, to re-attach after a restart
local function last_file() return S.state_dir() .. '/last-sessions.json' end

local function read_last()
  local f = io.open(last_file(), 'r')
  if not f then return {} end
  local ok, d = pcall(vim.json.decode, f:read('*a'))
  f:close()
  return ok and type(d) == 'table' and d or {}
end

function M.remember(cwd, id)
  local d = read_last()
  d[cwd] = id or nil
  if next(d) == nil then d = vim.empty_dict() end
  pcall(write, last_file(), d)
end

--- After a restart: re-attach the session this directory had, if its editor is gone.
function M.reattach()
  if S.session then return end
  local cwd = vim.fn.getcwd(-1, -1)
  local id = read_last()[cwd]
  if not id then return end
  local s = server().read_session(id)
  if not s then return M.remember(cwd, nil) end
  local ed = s.editor
  if ed and ed ~= vim.NIL and ed ~= server().socket() and vim.uv.fs_stat(ed) then
    -- still open elsewhere, unless that editor died and left its socket behind
    local pid = tonumber(tostring(ed):match('editor%-(%d+)%.sock$'))
    if not pid or vim.uv.kill(pid, 0) == 0 then return end
  end
  require('pairup').claim(id)
end

return M
