-- Box-and-arrow diagrams for tour mode, drawn as text.
--
-- The agent describes a graph (nodes + edges); this lays it out top-down in
-- ranks (a small Sugiyama: cycle breaking, longest-path ranks, dummy nodes for
-- long edges, barycenter ordering) and draws it with box-drawing characters.
-- Back edges (loops) are routed up a column on the right-hand side.
local M = {}

local U, D, L, R = 1, 2, 4, 8
local GLYPH = {
  [0] = ' ', [1] = '│', [2] = '│', [3] = '│', [4] = '─', [8] = '─', [12] = '─',
  [5] = '╯', [9] = '╰', [6] = '╮', [10] = '╭', [7] = '┤', [11] = '├', [13] = '┴', [14] = '┬', [15] = '┼',
}
local GAP = 4      -- horizontal space between neighbours in a rank
local MAXW = 26    -- wrap labels at this many cells

local function chars(s) return vim.fn.split(s, [[\zs]]) end
local function len(s) return vim.fn.strchars(s) end

local function wrap(text, width)
  local lines = {}
  for para in (text .. '\n'):gmatch('(.-)\n') do
    local cur = ''
    for word in para:gmatch('%S+') do
      if cur == '' then cur = word
      elseif len(cur) + 1 + len(word) <= width then cur = cur .. ' ' .. word
      else lines[#lines + 1] = cur; cur = word end
    end
    lines[#lines + 1] = cur
  end
  return lines
end

--- Lay out and draw `spec` = { nodes = { {id, label, detail?} }, edges = { {from, to, label?} } }.
--- Returns { lines = {string}, cells = {{string}}, boxes = { id -> {r, c, w, h} }, width, height }
--- or nil, error.
function M.render(spec)
  local nodes, byid = {}, {}
  for _, n in ipairs(spec.nodes or {}) do
    if type(n) == 'table' and n.id and not byid[tostring(n.id)] then
      local node = { id = tostring(n.id), label = tostring(n.label or n.id), detail = n.detail, out = {}, inn = {} }
      nodes[#nodes + 1] = node
      byid[node.id] = node
    end
  end
  if #nodes == 0 then return nil, 'the diagram has no nodes' end
  local edges = {}
  for _, e in ipairs(spec.edges or {}) do
    local a, b = byid[tostring(e.from)], byid[tostring(e.to)]
    if not a or not b then
      return nil, ('edge %s -> %s refers to an unknown node'):format(tostring(e.from), tostring(e.to))
    end
    edges[#edges + 1] = { from = a, to = b, label = e.label }
  end

  -- 1. break cycles: DFS in input order; an edge to a node on the stack is a back edge
  local state = {}
  local function dfs(n)
    state[n] = 'open'
    for _, e in ipairs(edges) do
      if e.from == n then
        if e.to == n or state[e.to] == 'open' then e.back = true
        elseif not state[e.to] then dfs(e.to) end
      end
    end
    state[n] = 'done'
  end
  for _, n in ipairs(nodes) do if not state[n] then dfs(n) end end

  -- 2. ranks: longest path from the sources
  for _, n in ipairs(nodes) do n.rank = 0 end
  for _ = 1, #nodes do
    local changed = false
    for _, e in ipairs(edges) do
      if not e.back and e.to.rank < e.from.rank + 1 then e.to.rank = e.from.rank + 1; changed = true end
    end
    if not changed then break end
  end
  local nranks = 0
  for _, n in ipairs(nodes) do nranks = math.max(nranks, n.rank + 1) end

  -- 3. boxes
  for _, n in ipairs(nodes) do
    n.text = wrap(n.label, MAXW)
    if n.detail and n.detail ~= '' then n.dim_from = #n.text + 1; vim.list_extend(n.text, wrap(n.detail, MAXW)) end
    local w = 0
    for _, l in ipairs(n.text) do w = math.max(w, len(l)) end
    n.w, n.h = w + 4, #n.text + 2
  end

  -- 4. chain long edges through dummy nodes (one cell wide), one segment per rank gap
  local ranks = {}
  for r = 0, nranks - 1 do ranks[r] = {} end
  for _, n in ipairs(nodes) do table.insert(ranks[n.rank], n) end
  local segs = {} -- forward segments between adjacent ranks
  for _, e in ipairs(edges) do
    if not e.back then
      local prev = e.from
      for r = e.from.rank + 1, e.to.rank - 1 do
        local d = { dummy = true, rank = r, w = 1, h = 0, out = {}, inn = {} }
        table.insert(ranks[r], d)
        segs[#segs + 1] = { from = prev, to = d }
        prev = d
      end
      segs[#segs + 1] = { from = prev, to = e.to, label = e.label, final = true }
    end
  end
  for _, s in ipairs(segs) do
    table.insert(s.from.out, s.to)
    table.insert(s.to.inn, s.from)
  end

  -- 5. order within ranks: barycenter sweeps
  local function index(r) for i, n in ipairs(ranks[r]) do n.pos = i end end
  for r = 0, nranks - 1 do index(r) end
  local function bary(n, nbrs)
    if #nbrs == 0 then return n.pos end
    local s = 0
    for _, m in ipairs(nbrs) do s = s + m.pos end
    return s / #nbrs
  end
  for _ = 1, 6 do
    for r = 1, nranks - 1 do
      for _, n in ipairs(ranks[r]) do n.key = bary(n, n.inn) end
      table.sort(ranks[r], function(a, b) if a.key ~= b.key then return a.key < b.key end return a.pos < b.pos end)
      index(r)
    end
    for r = nranks - 2, 0, -1 do
      for _, n in ipairs(ranks[r]) do n.key = bary(n, n.out) end
      table.sort(ranks[r], function(a, b) if a.key ~= b.key then return a.key < b.key end return a.pos < b.pos end)
      index(r)
    end
  end

  -- 6. x positions: pack, then pull nodes toward their neighbours' centres
  local function cx(n) return n.x + math.floor(n.w / 2) end
  for r = 0, nranks - 1 do
    local x = 0
    for _, n in ipairs(ranks[r]) do n.x = x; x = x + n.w + GAP end
  end
  local function place(r, nbr_of)
    local prev_end = nil
    for _, n in ipairs(ranks[r]) do
      local nb = nbr_of(n)
      local want = n.x
      if #nb > 0 then
        local s = 0
        for _, m in ipairs(nb) do s = s + cx(m) end
        want = math.floor(s / #nb + 0.5) - math.floor(n.w / 2)
      end
      if prev_end then want = math.max(want, prev_end + GAP) end
      n.x = want
      prev_end = n.x + n.w
    end
  end
  for _ = 1, 8 do
    for r = 1, nranks - 1 do place(r, function(n) return n.inn end) end
    for r = nranks - 2, 0, -1 do place(r, function(n) return n.out end) end
  end
  local minx = math.huge
  for r = 0, nranks - 1 do for _, n in ipairs(ranks[r]) do minx = math.min(minx, n.x) end end
  local width = 0
  for r = 0, nranks - 1 do
    for _, n in ipairs(ranks[r]) do
      n.x = n.x - minx
      width = math.max(width, n.x + n.w)
    end
  end

  -- 7. channels between ranks: one bus row per source that needs to move sideways,
  --    plus rows for back edges. Channel k sits below rank k (k = -1: above rank 0).
  local back = {}
  for _, e in ipairs(edges) do if e.back then back[#back + 1] = e end end
  local chan = {}
  for k = -1, nranks - 1 do chan[k] = { buses = {}, n = 0 } end
  local function bus(k, key)
    local c = chan[k]
    if not c.buses[key] then c.n = c.n + 1; c.buses[key] = c.n end
    return c.buses[key]
  end
  for _, s in ipairs(segs) do
    if cx(s.from) ~= cx(s.to) then s.bus = bus(s.from.rank, s.from) end
  end
  for i, e in ipairs(back) do
    e.col = width + 1 + 2 * (i - 1)
    e.bus_out = bus(e.from.rank, 'out' .. i)
    e.bus_in = bus(e.to.rank - 1, 'in' .. i)
  end
  if #back > 0 then width = width + 2 * #back end

  -- rows: [top channel] rank0 channel0 rank1 ... ; a channel is stem + buses + arrow row
  local row = 0
  local band, chrow = {}, {}
  for k = -1, nranks - 1 do
    if k >= 0 then
      band[k] = row
      local h = 0
      for _, n in ipairs(ranks[k]) do h = math.max(h, n.h) end
      ranks[k].h = h
      row = row + h
    end
    local c = chan[k]
    local stem = k >= 0 and 1 or 0
    local arrow = k < nranks - 1 and 1 or 0
    if k == -1 and c.n == 0 then arrow = 0 end
    if k == nranks - 1 and c.n == 0 then stem = 0 end
    c.top = row
    c.bus0 = row + stem - 1 -- bus i is at bus0 + i
    c.arrow = row + stem + c.n
    row = row + stem + c.n + arrow
  end
  local height = row

  -- 8. draw
  local cells, mask, fixed = {}, {}, {}
  for r = 0, height - 1 do
    cells[r], mask[r], fixed[r] = {}, {}, {}
    for c = 0, width - 1 do cells[r][c], mask[r][c] = ' ', 0 end
  end
  local function put(r, c, ch) if cells[r] and c >= 0 and c < width then cells[r][c] = ch; fixed[r][c] = true end end
  local function bits(r, c, b) if mask[r] and c >= 0 and c < width then mask[r][c] = bit.bor(mask[r][c], b) end end
  local function vline(c, r1, r2)
    if r1 > r2 then r1, r2 = r2, r1 end
    for r = r1, r2 do bits(r, c, bit.bor(r > r1 and U or 0, r < r2 and D or 0)) end
    if r1 == r2 then bits(r1, c, U + D) end
  end
  local function hline(r, c1, c2)
    if c1 > c2 then c1, c2 = c2, c1 end
    for c = c1, c2 do bits(r, c, bit.bor(c > c1 and L or 0, c < c2 and R or 0)) end
  end

  local boxes = {}
  for _, n in ipairs(nodes) do
    local top, left = band[n.rank], n.x
    n.top, n.bottom = top, top + n.h - 1
    boxes[n.id] = { r = top, c = left, w = n.w, h = n.h, dim_from = n.dim_from }
    put(top, left, '╭'); put(top, left + n.w - 1, '╮')
    put(n.bottom, left, '╰'); put(n.bottom, left + n.w - 1, '╯')
    for c = left + 1, left + n.w - 2 do put(top, c, '─'); put(n.bottom, c, '─') end
    for i, l in ipairs(n.text) do
      local r = top + i
      put(r, left, '│'); put(r, left + n.w - 1, '│')
      for c = left + 1, left + n.w - 2 do put(r, c, ' ') end
      for j, ch in ipairs(chars(l)) do put(r, left + 1 + j, ch) end
    end
  end
  -- dummies are vertical lines through their rank's band
  for k = 0, nranks - 1 do
    for _, n in ipairs(ranks[k]) do
      if n.dummy then vline(n.x, band[k], band[k] + ranks[k].h - 1) end
    end
  end
  local labels = {}
  -- where a segment leaves its source: below the box (or the dummy's band)
  local function exit_row(n)
    if n.dummy then return band[n.rank] + ranks[n.rank].h - 1 end
    return n.bottom
  end
  for _, s in ipairs(segs) do
    local c = chan[s.from.rank]
    local x1, x2 = cx(s.from), cx(s.to)
    if not s.from.dummy then put(s.from.bottom, x1, '┬') end
    local r0 = exit_row(s.from) + (s.from.dummy and 0 or 1)
    local target_row = s.to.dummy and band[s.to.rank] or c.arrow
    if s.bus then
      local br = c.bus0 + s.bus
      vline(x1, r0, br)
      hline(br, x1, x2)
      vline(x2, br, target_row)
    else
      vline(x1, r0, target_row)
    end
    if not s.to.dummy then
      put(c.arrow, x2, '▼')
      if s.label and s.label ~= '' then labels[#labels + 1] = { r = c.arrow, x = x2, text = s.label } end
    end
  end
  for _, e in ipairs(back) do
    local co, ci = chan[e.from.rank], chan[e.to.rank - 1]
    local x1, x2 = cx(e.from), cx(e.to)
    -- leave beside any forward exit so the two don't merge
    if x1 + 1 < e.from.x + e.from.w - 1 then x1 = x1 + 1 end
    if #e.to.inn > 0 and x2 + 1 < e.to.x + e.to.w - 1 then x2 = x2 + 1 end
    put(e.from.bottom, x1, '┬')
    local bo, bi = co.bus0 + e.bus_out, ci.bus0 + e.bus_in
    vline(x1, e.from.bottom + 1, bo)
    hline(bo, x1, e.col)
    vline(e.col, bi, bo)
    hline(bi, x2, e.col)
    vline(x2, bi, ci.arrow)
    put(ci.arrow, x2, '▼')
    if e.label and e.label ~= '' then labels[#labels + 1] = { r = ci.arrow, x = x2, text = e.label } end
  end
  for r = 0, height - 1 do
    for c = 0, width - 1 do
      if not fixed[r][c] and mask[r][c] ~= 0 then cells[r][c] = GLYPH[mask[r][c]] end
    end
  end
  -- an edge label goes right of its arrow, else left of it, else as much as fits on the right
  local function free(r, c1, n)
    for c = c1, c1 + n - 1 do
      if c < 0 or c >= width or cells[r][c] ~= ' ' then return false end
    end
    return true
  end
  for _, l in ipairs(labels) do
    local cs = chars(l.text)
    local c = free(l.r, l.x + 2, #cs) and l.x + 2 or free(l.r, l.x - 1 - #cs, #cs) and l.x - 1 - #cs or l.x + 2
    for _, ch in ipairs(cs) do
      if c >= width or cells[l.r][c] ~= ' ' then break end
      cells[l.r][c] = ch
      c = c + 1
    end
  end

  local lines, grid = {}, {}
  for r = 0, height - 1 do
    local row_cells = {}
    for c = 0, width - 1 do row_cells[c + 1] = cells[r][c] end
    grid[r + 1] = row_cells
    lines[r + 1] = (table.concat(row_cells):gsub('%s+$', ''))
  end
  return { lines = lines, cells = grid, boxes = boxes, width = width, height = height }
end

--- Byte range [s, e) on 0-based `row` covering cells [c, c + w) of a rendered diagram.
function M.byte_range(d, row, c, w)
  local cells = d.cells[row + 1]
  local s = 0
  for i = 1, c do s = s + #(cells[i] or ' ') end
  local e = s
  for i = c + 1, c + w do e = e + #(cells[i] or ' ') end
  local line_len = #d.lines[row + 1]
  return math.min(s, line_len), math.min(e, line_len)
end

--- The node whose box covers (0-based row, byte col), if any.
function M.node_at(d, row, bytecol)
  for id, b in pairs(d.boxes) do
    if row >= b.r and row < b.r + b.h then
      local s, e = M.byte_range(d, row, b.c, b.w)
      if bytecol >= s and bytecol < e then return id end
    end
  end
end

return M
