-- Tracks changes the agent didn't make itself, so it can be told about them:
--   * edits the user makes in any file buffer (saved or not),
--   * files changed on disk outside the editor while the agent was paused,
--   * files a Bash command changed behind the editor's back.
local S = require('pairup.state')
local U = require('pairup.util')
local api = vim.api

local M = {}
local base = {}          -- buf -> { text, tick }: content as last reported to the agent
local disk_snap = nil    -- path -> "mtime:size" taken when the agent was paused
local MAX_FILE, MAX_TOTAL = 6000, 20000

-- Build/cache output that tools write as a side effect: never worth a warning.
-- (Anything gitignored is skipped anyway; these cover repos without ignores.)
M.ignore = {
  '__pycache__/', '%.py[co]$', '%.pytest_cache/', '%.mypy_cache/', '%.ruff_cache/', '%.egg%-info/',
  '^%.venv/', '/%.venv/', 'node_modules/', '^target/', '^build/', '^dist/', '%.o$', '%.class$',
  '%.tsbuildinfo$', '^coverage/', '^%.coverage$', '^%.next/', '^%.cache/', '^zig%-cache/', '^%.zig%-cache/',
}

local function ignored(root, abs)
  local state = require('pairup.state').state_dir()
  if vim.startswith(abs, state .. '/') then return true end
  local rel = abs:sub(#root + 2)
  for _, pat in ipairs(M.ignore) do
    if rel:find(pat) then return true end
  end
  return false
end

local function is_file_buf(b)
  return api.nvim_buf_is_valid(b) and api.nvim_buf_is_loaded(b) and vim.bo[b].buftype == ''
      and api.nvim_buf_get_name(b) ~= ''
end

--- Take `buf`'s current content as known to the agent.
function M.baseline(buf)
  if is_file_buf(buf) then base[buf] = { text = U.buf_text(buf), tick = vim.b[buf].changedtick } end
end

function M.baseline_all()
  for _, b in ipairs(api.nvim_list_bufs()) do M.baseline(b) end
end

-- Git roots of interest: the project plus every repo tab.
local function roots()
  local set = { [U.root_of(S.cwd or vim.fn.getcwd())] = true }
  for r in pairs(require('pairup.layout').tabs()) do set[r] = true end
  return vim.tbl_keys(set)
end

--- path -> "mtime:size" for every file git reports as changed or untracked.
function M.disk_state()
  local st = {}
  for _, root in ipairs(roots()) do
    local r = vim.system({ 'git', '-C', root, 'status', '--porcelain=v1', '-z', '--untracked-files=all' },
      { text = true }):wait()
    if r.code == 0 then
      local entries = vim.split(r.stdout or '', '\0', { trimempty = true })
      local i = 1
      while i <= #entries do
        local e = entries[i]
        local code, path = e:sub(1, 2), e:sub(4)
        if code:find('R') or code:find('C') then i = i + 1 end -- rename: next entry is the source
        local abs = root .. '/' .. path
        if not ignored(root, abs) then
          local s = vim.uv.fs_stat(abs)
          st[abs] = s and (s.mtime.sec .. '.' .. s.mtime.nsec .. ':' .. s.size) or 'deleted'
        end
        i = i + 1
      end
    end
  end
  return st
end

--- Files whose state differs between two disk_state() snapshots.
function M.disk_diff(a, b)
  local out = {}
  for p, v in pairs(b) do if a[p] ~= v then out[#out + 1] = p end end
  for p in pairs(a) do
    if b[p] == nil then out[#out + 1] = p end -- e.g. reverted to HEAD
  end
  table.sort(out)
  return out
end

function M.on_pause()
  M.baseline_all()
  disk_snap = M.disk_state()
end

local function unified(a, b)
  return vim.text.diff(a .. '\n', b .. '\n', { ctxlen = 3 }) or ''
end

--- Everything the user changed since it was last reported; nil if nothing.
--- Resets the baselines, so each change is reported once.
function M.collect()
  local typing = require('pairup.typer').current
  local parts, files, total = {}, {}, 0
  for buf, b in pairs(base) do
    if not is_file_buf(buf) then
      base[buf] = nil
    elseif vim.b[buf].changedtick ~= b.tick and not (typing and typing.buf == buf) then
      local now = U.buf_text(buf)
      if now ~= b.text then
        local path = api.nvim_buf_get_name(buf)
        local rel = U.relpath(path)
        local d = unified(b.text, now)
        if #d > MAX_FILE then d = d:sub(1, MAX_FILE) .. '\n… (diff truncated; re-read the file)\n' end
        if total + #d > MAX_TOTAL then
          d = '(diff omitted for length; re-read the file)\n'
        end
        total = total + #d
        parts[#parts + 1] = ('%s (%s in the editor)\n```diff\n%s```'):format(rel,
          vim.bo[buf].modified and 'unsaved' or 'saved', d)
        files[#files + 1] = rel
      end
      base[buf] = { text = now, tick = vim.b[buf].changedtick }
    end
  end
  if disk_snap then
    local changed = M.disk_diff(disk_snap, M.disk_state())
    disk_snap = nil
    local extra = {}
    for _, p in ipairs(changed) do
      local rel = U.relpath(p)
      if not vim.tbl_contains(files, rel) then extra[#extra + 1] = rel end
    end
    if #extra > 0 then
      parts[#parts + 1] = 'Changed on disk outside the editor (re-read before relying on them):\n  '
          .. table.concat(extra, '\n  ')
      vim.list_extend(files, extra)
    end
  end
  if #parts == 0 then return nil end
  require('pairup.ui').event('↳', 'told the agent about your changes: ' .. table.concat(files, ', '), 'PairupUser')
  return 'While you were paused, the user made these changes themselves:\n\n' .. table.concat(parts, '\n\n')
      .. '\n\nTreat them as intentional: build on them and do not revert them unless the user asks. '
      .. 'Your view of these files is now outdated; re-read before editing near these changes.'
end

--- Append the change report (if any) to a message for the agent.
function M.with_changes(text)
  local r = M.collect()
  if not r then return text end
  return (text and text ~= '' and (text .. '\n\n') or '') .. r
end

function M.setup()
  local g = api.nvim_create_augroup('pairup_tracker', { clear = true })
  api.nvim_create_autocmd({ 'BufReadPost', 'BufNewFile' }, {
    group = g,
    callback = function(a)
      if S.session then vim.schedule(function() M.baseline(a.buf) end) end
    end,
  })
  api.nvim_create_autocmd('BufWipeout', { group = g, callback = function(a) base[a.buf] = nil end })
end

return M
