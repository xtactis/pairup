-- Review mode: a tour stop that shows what changed since a git ref. `pairup mcp`
-- (which runs git inside the agent's sandbox) sends the old text and the changed
-- hunks with the show call:
--   review = { base, status = added|deleted|modified|unchanged, old, hunks, added, removed }
--   hunks  = { {i1, i2, j1, j2}, ... }  old lines i1..i2 became new lines j1..j2
--            (0-based, half-open; i1 == i2 is a pure insertion, j1 == j2 a pure deletion)
-- In the buffer: added lines get DiffAdd, changed lines DiffChange (both with a
-- sign), and the old lines they replaced or that were deleted are shown in
-- place as virtual lines in DiffDelete.
local api = vim.api

local M = {}
local ns = api.nvim_create_namespace('pairup_review')
local marked = {} -- buffers carrying marks

function M.clear()
  for b in pairs(marked) do
    if api.nvim_buf_is_valid(b) then api.nvim_buf_clear_namespace(b, ns, 0, -1) end
  end
  marked = {}
end

local function old_lines(text)
  if not text or text == '' then return {} end
  local l = vim.split(text, '\n', { plain = true })
  if l[#l] == '' then l[#l] = nil end
  return l
end

--- Mark `buf` for a stop; returns the number of marked (added/changed) lines and deleted lines shown.
function M.apply(buf, rv, width)
  M.clear()
  if not rv or rv.status == 'unchanged' then return 0, 0 end
  marked[buf] = true
  local n = api.nvim_buf_line_count(buf)
  local added, deleted = 0, 0
  local function line_mark(row, group, sign, sign_hl)
    if row >= 0 and row < n then
      api.nvim_buf_set_extmark(buf, ns, row, 0, {
        line_hl_group = group, sign_text = sign, sign_hl_group = sign_hl, priority = 120,
      })
      added = added + 1
    end
  end
  if rv.status == 'deleted' then
    for r = 0, n - 1 do line_mark(r, 'PairupReviewDelete', '-', 'PairupReviewSignDelete') end
    return 0, n
  end
  if rv.status == 'added' then
    for r = 0, n - 1 do line_mark(r, 'PairupReviewAdd', '+', 'PairupReviewSignAdd') end
    return added, 0
  end
  local old = old_lines(rv.old)
  width = width or 100
  for _, h in ipairs(rv.hunks or {}) do
    local i1, i2, j1, j2 = h[1], h[2], h[3], h[4]
    for r = j1, j2 - 1 do
      if i1 == i2 then line_mark(r, 'PairupReviewAdd', '+', 'PairupReviewSignAdd')
      else line_mark(r, 'PairupReviewChange', '~', 'PairupReviewSignChange') end
    end
    if i2 > i1 then
      local virt = {}
      for k = i1 + 1, i2 do
        local text = '- ' .. (old[k] or '')
        virt[#virt + 1] = { { text .. string.rep(' ', math.max(0, width - vim.fn.strdisplaywidth(text))), 'PairupReviewDelete' } }
      end
      deleted = deleted + #virt
      local row, above = j1, true
      if row >= n then row, above = n - 1, false end -- deleted at the very end of the file
      api.nvim_buf_set_extmark(buf, ns, math.max(0, row), 0, { virt_lines = virt, virt_lines_above = above, priority = 120 })
    end
  end
  return added, deleted
end

--- What the marks of `buf` are, for the test hook: { added = rows, changed = rows, deleted = { text } }.
function M.inspect(buf)
  local out = { added = {}, changed = {}, deleted = {} }
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    local d = m[4]
    if d.line_hl_group == 'PairupReviewAdd' then table.insert(out.added, m[2] + 1)
    elseif d.line_hl_group == 'PairupReviewChange' then table.insert(out.changed, m[2] + 1)
    elseif d.line_hl_group == 'PairupReviewDelete' then table.insert(out.deleted, '(whole line) ' .. (api.nvim_buf_get_lines(buf, m[2], m[2] + 1, false)[1] or ''))
    end
    for _, vl in ipairs(d.virt_lines or {}) do
      table.insert(out.deleted, vim.trim(vl[1][1]))
    end
  end
  return out
end

return M
