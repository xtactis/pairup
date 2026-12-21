local S = require('pairup.state')
local M = {}

-- vim.json encodes {} as [], which breaks JSON objects in the protocol.
function M.obj(t)
  if t == nil or next(t) == nil then return vim.empty_dict() end
  return t
end

function M.abspath(p)
  if not p or p == '' then return nil end
  p = vim.fs.normalize(p)
  if not p:match('^/') then p = vim.fs.joinpath(S.cwd or vim.fn.getcwd(), p) end
  return vim.fs.normalize(p)
end

function M.relpath(p)
  local base = S.cwd or vim.fn.getcwd()
  local r = vim.fs.relpath(base, p)
  return r or p
end

function M.root_of(path)
  return vim.fs.root(path, '.git') or S.cwd or vim.fn.getcwd()
end

-- Split on "\n" keeping empty pieces ("a\n" -> {"a", ""}).
function M.split_lines(s)
  return vim.split(s, '\n', { plain = true })
end

-- Position after inserting/traversing `text` starting at (row, col) (0-based, byte col).
function M.advance(row, col, text)
  local lines = M.split_lines(text)
  if #lines == 1 then return row, col + #text end
  return row + #lines - 1, #lines[#lines]
end

-- 0-based byte offset in buffer text -> 0-based (row, col).
function M.offset_to_pos(buf, off)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local acc = 0
  for i, l in ipairs(lines) do
    if off <= acc + #l then return i - 1, off - acc end
    acc = acc + #l + 1
  end
  return #lines - 1, #(lines[#lines] or '')
end

function M.buf_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end

-- Load (but don't display) a file buffer.
function M.file_buf(path)
  local buf = vim.fn.bufadd(path)
  vim.bo[buf].buflisted = true
  if not vim.api.nvim_buf_is_loaded(buf) then
    -- another editor may have the file open (swap file): open it anyway instead of
    -- failing with E325; the change tracker catches edits made elsewhere
    local sm = vim.o.shortmess
    vim.o.shortmess = sm .. 'A'
    local ok, err = pcall(vim.fn.bufload, buf)
    vim.o.shortmess = sm
    if not ok then error(err, 0) end
  end
  return buf
end

function M.log(msg)
  local f = io.open(S.state_dir() .. '/pairup.log', 'a')
  if f then
    f:write(os.date('%H:%M:%S '), msg, '\n')
    f:close()
  end
end

return M
