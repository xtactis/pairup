-- Tour mode: the agent walks the user through code, one stop at a time.
--   show     opens a file range with an explanation and waits for the user
--            to press next (or ask something),
--   diagram  draws the moving parts in a side window; the box for the current
--            stop is highlighted, boxes already visited are marked.
-- The user can step back through earlier stops locally (no agent round trip).
local S = require('pairup.state')
local U = require('pairup.util')
local ui = require('pairup.ui')
local layout = require('pairup.layout')
local Dg = require('pairup.diagram')
local review = require('pairup.review')
local api = vim.api

local M = {}
local ns = api.nvim_create_namespace('pairup_diagram')

M.NEXT = 'The user read this stop and pressed next. Continue with the next stop right away '
    .. '(or, if this was the last one, wrap up the tour).'
M.ASKED = 'They asked this while looking at the stop above. Answer with say (keep it short; call '
    .. 'show if answering needs other code on screen). When they tell you to continue, carry on '
    .. 'with the tour from where you were.'

function M.diagram_buf()
  local b, created = ui.panel_buf('pairup://diagram', 'pairup-diagram')
  if created then
    vim.keymap.set('n', '<CR>', M.select_node, { buffer = b, nowait = true, silent = true, desc = 'pairup diagram: go to node' })
  end
  return b
end

function M.notes_buf()
  return (ui.panel_buf('pairup://notes', 'markdown'))
end

local function current_node()
  local i = S.stop_view or #S.stops
  return S.stops[i] and S.stops[i].node
end

-- What each cell of the diagram is, for highlighting: box border / label / detail,
-- edge line, arrowhead or edge label (nil for blank cells).
local function cell_kinds(d)
  local owner = {}
  for id, b in pairs(d.boxes) do
    for r = b.r, b.r + b.h - 1 do
      owner[r] = owner[r] or {}
      for c = b.c, b.c + b.w - 1 do
        local border = r == b.r or r == b.r + b.h - 1 or c == b.c or c == b.c + b.w - 1
        local part = border and 'border' or (b.dim_from and r > b.r + b.dim_from - 1) and 'detail' or 'label'
        owner[r][c] = { id = id, part = part }
      end
    end
  end
  return owner
end

local BOX_HL = { border = 'PairupDiagramBorder', label = 'PairupDiagramLabel', detail = 'PairupDiagramDetail' }

--- Re-apply the diagram highlights: parts of boxes and edges, the current stop's
--- box (filled) and boxes already visited (coloured border).
function M.highlight()
  if not S.diagram then return end
  local d, buf = S.diagram.render, M.diagram_buf()
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local seen = {}
  for _, st in ipairs(S.stops) do if st.node then seen[st.node] = true end end
  local cur = current_node()
  d.kinds = d.kinds or cell_kinds(d)
  for r = 0, d.height - 1 do
    local cells, owner = d.cells[r + 1], d.kinds[r] or {}
    local line_len = #(d.lines[r + 1] or '')
    -- runs of cells with the same highlight group
    local col, run_hl, run_s = 0, nil, 0
    local function flush(e)
      if run_hl and e > run_s then
        api.nvim_buf_set_extmark(buf, ns, r, run_s, { end_col = math.min(e, line_len), hl_group = run_hl, priority = 150 })
      end
    end
    for c = 0, d.width - 1 do
      local ch = cells[c + 1] or ' '
      local o = owner[c]
      local hl
      if o then
        if o.id == cur then hl = o.part == 'detail' and 'PairupDiagramActiveDetail' or 'PairupDiagramActive'
        elseif seen[o.id] and o.part == 'border' then hl = 'PairupDiagramSeen'
        else hl = BOX_HL[o.part] end
      elseif ch == '▼' then hl = 'PairupDiagramArrow'
      elseif ch:match('^[─│╭╮╰╯├┤┬┴┼]$') then hl = 'PairupDiagramEdge'
      elseif ch ~= ' ' then hl = 'PairupDiagramEdgeLabel' end
      if hl ~= run_hl then
        flush(col)
        run_hl, run_s = hl, col
      end
      col = col + #ch
      if col >= line_len then break end
    end
    flush(col)
  end
  -- keep the current box in view
  local b = cur and d.boxes[cur]
  local win = layout.diagram_win()
  if b and win then
    api.nvim_win_call(win, function()
      local h = api.nvim_win_get_height(win)
      local top = vim.fn.line('w0')
      if b.r + 1 < top or b.r + b.h > top + h - 1 then
        vim.fn.winrestview({ topline = math.max(1, b.r + 1 - math.floor((h - b.h) / 2)) })
      end
      local s = Dg.byte_range(d, b.r, b.c, 1)
      pcall(api.nvim_win_set_cursor, win, { b.r + 1, s })
    end)
  end
end

function M.set_diagram(spec)
  local d, err = Dg.render(spec)
  if not d then return nil, err end
  S.diagram = { spec = spec, render = d }
  local buf = M.diagram_buf()
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, d.lines)
  vim.bo[buf].modifiable = false
  layout.ensure_diagram(d.width, d.height, spec.title)
  M.highlight()
  return d
end

local function notes_lines(i, st, live)
  local key = function(k, fallback)
    local P = require('pairup')
    local lhs = P.config.panel_keys and P.config.panel_keys[k]
    return lhs or fallback
  end
  local lines = {}
  local loc = U.relpath(st.path) .. ':' .. st.s .. (st.e ~= st.s and ('-' .. st.e) or '')
  lines[#lines + 1] = ('## %d/%s · %s'):format(i, #S.plan > 0 and tostring(math.max(#S.plan, #S.stops)) or '?', st.title or loc)
  lines[#lines + 1] = '`' .. loc .. '`' .. (st.review and M.review_tag(st.review) or '')
  lines[#lines + 1] = ''
  vim.list_extend(lines, U.split_lines(vim.trim(st.text or '')))
  lines[#lines + 1] = ''
  if not live then
    lines[#lines + 1] = ('_(an earlier stop: %s goes forward again)_'):format(key('next', 'n'))
  elseif S.show_waiter then
    lines[#lines + 1] = ('_%s next · %s back · %s ask_'):format(key('next', 'n'), key('prev', 'N'), key('ask', 'a'))
  end
  return lines
end

--- Put stop i on screen: code range, notes, diagram and outline.
function M.render_stop(i)
  local st = S.stops[i]
  if not st then return end
  local live = i == #S.stops
  S.stop_view = (not live) and i or nil
  local label = U.relpath(st.path) .. ':' .. st.s .. '-' .. st.e .. (st.title and ('  — ' .. st.title) or '')
  local rv = st.review
  if rv then label = label .. M.review_tag(rv) end
  local win, buf = layout.show_stop(st.path, st.s, st.e, label, { buf = st.buf, review = rv ~= nil and rv.status ~= 'unchanged' })
  if rv then
    S.review_marks = { review.apply(buf, rv, api.nvim_win_get_width(win)) }
    S.review_buf = buf
  else
    review.clear()
    S.review_buf = nil
  end
  M.render_notes(i)
  M.highlight()
  ui.render()
end

function M.render_notes(i)
  local st, live = S.stops[i], i == #S.stops
  local buf = M.notes_buf()
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, notes_lines(i, st, live))
  vim.bo[buf].modifiable = false
  for _, w in ipairs(vim.fn.win_findbuf(buf)) do pcall(api.nvim_win_set_cursor, w, { 1, 0 }) end
end

--- The show tool: put a stop on screen and wait for the user.
--- A short note on what the review stop compares: " · review vs main: +3 −1".
function M.review_tag(rv)
  if rv.status == 'unchanged' then return ('  · unchanged since %s'):format(rv.base) end
  if rv.status == 'added' then return ('  · new since %s'):format(rv.base) end
  if rv.status == 'deleted' then return ('  · deleted since %s'):format(rv.base) end
  if not rv.hunks then return ('  · changed since %s'):format(rv.base) end
  return ('  · vs %s: +%d −%d'):format(rv.base, rv.added or 0, rv.removed or 0)
end

--- The old text of a file that no longer exists, as a read-only scratch buffer.
local function deleted_buf(path, old)
  local name = 'pairup://deleted/' .. U.relpath(path)
  local b = vim.fn.bufnr(name)
  if b == -1 then
    b = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(b, name)
  end
  vim.bo[b].modifiable = true
  local lines = U.split_lines(old or '')
  if lines[#lines] == '' then lines[#lines] = nil end
  api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable = false
  vim.bo[b].bufhidden = 'hide'
  local ft = vim.filetype.match({ filename = path })
  if ft then vim.bo[b].filetype = ft end
  return b
end
M.deleted_buf = deleted_buf

function M.show(a, reply)
  local path = U.abspath(a.path)
  if not path then return reply('path is required', true) end
  local rv = type(a.review) == 'table' and a.review or nil
  local buf
  if rv and rv.status == 'deleted' then
    buf = deleted_buf(path, rv.old)
  else
    if not vim.uv.fs_stat(path) and vim.fn.bufexists(path) == 0 then return reply('File does not exist: ' .. path, true) end
    buf = U.file_buf(path)
  end
  local n = api.nvim_buf_line_count(buf)
  if (tonumber(a.start_line) or 1) > n or (tonumber(a.end_line) or 0) > n + 1 then
    -- usually line numbers from a `cat -n` over several files, or from memory
    return reply(('%s has only %d lines, so lines %s-%s do not exist. Re-read the file on its own and '
      .. 'take the line numbers from that.'):format(U.relpath(path), n, tostring(a.start_line), tostring(a.end_line)), true)
  end
  local s = math.max(1, math.min(n, tonumber(a.start_line) or 1))
  local e = math.max(s, math.min(n, tonumber(a.end_line) or s))
  if a.node and S.diagram and not S.diagram.render.boxes[tostring(a.node)] then
    return reply(('No diagram node with id %q (ids: %s).'):format(tostring(a.node),
      table.concat(vim.tbl_keys(S.diagram.render.boxes), ', ')), true)
  end
  -- outline: this item is active, the one before is done
  if a.item then
    for _, it in ipairs(S.plan) do
      if it.id == tostring(a.item) then it.status = 'active'
      elseif it.status == 'active' then it.status = 'done' end
    end
  end
  if S.resumed then
    -- the call that was waiting when the editor went away, sent again: replace its restored copy
    S.resumed = false
    local last = S.stops[#S.stops]
    if last and last.path == path and last.s == s and last.e == e and last.node == (a.node and tostring(a.node)) then
      table.remove(S.stops)
    end
  end
  table.insert(S.stops, { path = path, s = s, e = e, title = a.title, text = a.explanation or '', node = a.node and tostring(a.node),
    review = rv, buf = (rv and rv.status == 'deleted') and buf or nil })
  table.insert(S.trail, { path = path, kind = 'tour', lnum = s })
  ui.event('📍', ('%d. %s:%d-%d%s'):format(#S.stops, U.relpath(path), s, e, a.title and ('  — ' .. a.title) or ''), 'PairupActive')

  local finished = false
  local function finish(text)
    if finished then return end
    finished = true
    S.show_waiter = nil
    if S.chat_waiter == M._chat then S.chat_waiter = nil end
    M._chat = nil
    if not S.stop_view then M.render_notes(#S.stops) end -- drop the key hint
    ui.render()
    reply(text)
  end
  S.show_waiter = function() finish(M.NEXT) end
  M._chat = function(msg, raw) finish(raw and msg or (msg .. '\n\n' .. M.ASKED)) end
  S.chat_waiter = M._chat
  M.render_stop(#S.stops)
  require('pairup.attention').waiting('stop', ('your turn: stop %d%s, press next when you have read it'):format(
    #S.stops, a.title and (' — ' .. a.title) or ''))
end

function M.next()
  if S.stop_view then
    return M.render_stop(S.stop_view + 1)
  end
  if S.show_waiter then return S.show_waiter() end
  if S.finished then return ui.notify('the tour is over; ask a follow-up (chat), switch modes or end the session') end
  if S.chat_waiter then return require('pairup').continue() end
  ui.notify('the agent is preparing the next stop')
end

function M.prev()
  local i = (S.stop_view or #S.stops) - 1
  if i < 1 then return ui.notify('this is the first stop') end
  M.render_stop(i)
end

--- <CR> in the diagram: revisit the stop for that box, or ask the agent about it.
function M.select_node()
  if not S.diagram then return end
  local pos = api.nvim_win_get_cursor(0)
  local id = Dg.node_at(S.diagram.render, pos[1] - 1, pos[2])
  if not id then return end
  for i = #S.stops, 1, -1 do
    if S.stops[i].node == id then return M.render_stop(i) end
  end
  local label = id
  for _, nd in ipairs(S.diagram.spec.nodes or {}) do
    if tostring(nd.id) == id then label = nd.label or id end
  end
  require('pairup').deliver(('The user picked "%s" (node %s) in the diagram and wants to look at it next. '
    .. 'Show them that part (with show), then continue the tour.'):format(label, id), true)
end

return M
