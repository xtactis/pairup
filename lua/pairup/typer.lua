-- The typing engine: turns an (old -> new) replacement into minimal hunks and
-- "types" them into a buffer at the configured speed.
local S = require('pairup.state')
local U = require('pairup.util')
local api = vim.api

local M = {}
local ns_typed = api.nvim_create_namespace('pairup_typed')
local ns_del = api.nvim_create_namespace('pairup_delete')
M.ns_typed = ns_typed
M.current = nil

local function is_cont(b) return b and b >= 0x80 and b < 0xC0 end

-- Minimal ops turning `old` into `new`: list of {off, del, ins}, `off` a 0-based
-- byte offset into `old`, ascending and non-overlapping.
function M.diff_ops(old, new)
  if old == new then return {} end
  local oe, ne = old .. '\n', new .. '\n'
  local function starts(s)
    local t = { 0 }
    for i = 1, #s do
      if s:byte(i) == 10 then t[#t + 1] = i end
    end
    return t -- t[k] = start of line k; t[#t] = #s
  end
  local lo, ln = starts(oe), starts(ne)
  local hunks = vim.text.diff(oe, ne, { result_type = 'indices' }) --[[@as integer[][] ]]
  local ops = {}
  for _, h in ipairs(hunks) do
    local sa, ca, sb, cb = h[1], h[2], h[3], h[4]
    local a0 = ca > 0 and lo[sa] or lo[sa + 1]
    local a1 = ca > 0 and lo[sa + ca] or a0
    local b0 = cb > 0 and ln[sb] or ln[sb + 1]
    local b1 = cb > 0 and ln[sb + cb] or b0
    local del, ins = oe:sub(a0 + 1, a1), ne:sub(b0 + 1, b1)
    local p, maxp = 0, math.min(#del, #ins)
    while p < maxp and del:byte(p + 1) == ins:byte(p + 1) do p = p + 1 end
    while p > 0 and (is_cont(del:byte(p + 1)) or is_cont(ins:byte(p + 1))) do p = p - 1 end
    local s, maxs = 0, math.min(#del, #ins) - p
    while s < maxs and del:byte(#del - s) == ins:byte(#ins - s) do s = s + 1 end
    while s > 0 and (is_cont(del:byte(#del - s + 1)) or is_cont(ins:byte(#ins - s + 1))) do s = s - 1 end
    local op = { off = a0 + p, del = del:sub(p + 1, #del - s), ins = ins:sub(p + 1, #ins - s) }
    -- An op that reaches the synthetic trailing "\n" is rotated one char left:
    -- "b\n" deleted/inserted at a line start == "\nb" one position earlier.
    if op.off + #op.del > #old and op.off > 0 then
      op.off = op.off - 1
      if #op.del > 0 then op.del = '\n' .. op.del:sub(1, -2) end
      if #op.ins > 0 then op.ins = '\n' .. op.ins:sub(1, -2) end
    end
    if #op.del > 0 or #op.ins > 0 then ops[#ops + 1] = op end
  end
  return ops
end

-- Apply ops to a plain string (used by tests and as the instant path).
function M.apply_ops(text, ops)
  local shift = 0
  for _, op in ipairs(ops) do
    local o = op.off + shift
    text = text:sub(1, o) .. op.ins .. text:sub(o + #op.del + 1)
    shift = shift + #op.ins - #op.del
  end
  return text
end

local function cps() return math.max(1, S.wpm) * (S.mult or 1) * 5 / 60 end

-- Next chunk of `s` starting at byte `i` (1-based) with `n` characters; after a
-- newline, the following indentation comes for free (editors auto-indent).
local function take(s, i, n)
  local j = i
  while n > 0 and j <= #s do
    local b = s:byte(j)
    local len = b < 0x80 and 1 or b < 0xE0 and 2 or b < 0xF0 and 3 or 4
    j = j + len
    n = n - 1
    if b == 10 then
      while j <= #s and (s:byte(j) == 32 or s:byte(j) == 9) do j = j + 1 end
    end
  end
  return s:sub(i, j - 1), j
end

local function set_text(buf, r1, c1, r2, c2, text)
  api.nvim_buf_set_text(buf, r1, c1, r2, c2, U.split_lines(text))
end

--- Start typing a job.
--- spec = { buf, base (0-based byte offset of the replaced region), ops,
---          follow = fn(row, col), on_done = fn(result) }
--- result = { ok = bool, reason = 'done'|'interrupted'|'user_modified'|'mismatch', typed, total, message }
function M.start(spec)
  local buf = spec.buf
  local job = {
    buf = buf,
    snapshot = api.nvim_buf_get_lines(buf, 0, -1, false),
    was_modified = vim.bo[buf].modified,
    ops = spec.ops, i = 0, shift = 0, base = spec.base,
    typed = 0, total = 0,
    fast = spec.fast or 0, -- characters already seen by the user: replay them instantly
    follow = spec.follow or function() end,
    on_done = spec.on_done,
  }
  for _, op in ipairs(job.ops) do job.total = job.total + #op.ins end
  api.nvim_buf_clear_namespace(buf, ns_typed, 0, -1)
  M.current = job

  local function finish(res)
    if job.timer then job.timer:stop(); job.timer:close(); job.timer = nil end
    api.nvim_buf_clear_namespace(buf, ns_del, 0, -1)
    if M.current == job then M.current = nil end
    res.typed, res.total = job.typed, job.total
    job.on_done(res)
  end
  job.finish = finish

  local function next_op()
    job.i = job.i + 1
    local op = job.ops[job.i]
    if not op then return finish({ ok = true, reason = 'done' }) end
    local off = spec.base + op.off + job.shift
    local r, c = U.offset_to_pos(buf, off)
    job.op, job.row, job.col, job.k = op, r, c, 1
    job.start_row, job.start_col = r, c
    job.mark = nil
    if #op.del > 0 then
      local er, ec = U.advance(r, c, op.del)
      local have = table.concat(api.nvim_buf_get_text(buf, r, c, er, ec, {}), '\n')
      if have ~= op.del then return finish({ ok = false, reason = 'mismatch' }) end
      api.nvim_buf_set_extmark(buf, ns_del, r, c, { end_row = er, end_col = ec, hl_group = 'PairupDelete' })
      job.phase, job.wait = 'del', math.min(900, 250 + #op.del * 3) / 1000
      job.follow(r, c)
    else
      job.phase = 'type'
    end
  end

  local function tick(dt)
    if job.tick_lock then return end
    if vim.b[buf].changedtick ~= job.tick_seen and job.tick_seen then
      return finish({ ok = false, reason = 'user_modified' })
    end
    if job.phase == 'del' then
      if job.fast > 0 then job.wait = 0 end
      job.wait = job.wait - dt
      if job.wait > 0 then return end
      api.nvim_buf_clear_namespace(buf, ns_del, 0, -1)
      local op = job.op
      local er, ec = U.advance(job.row, job.col, op.del)
      set_text(buf, job.row, job.col, er, ec, '')
      job.shift = job.shift - #op.del
      job.phase, job.budget = 'type', 0
    elseif job.phase == 'type' then
      local op = job.op
      if job.k > #op.ins then return next_op() end
      local chunk, nk
      if job.fast > 0 then
        chunk, nk = take(op.ins, job.k, job.fast)
        job.fast = math.max(0, job.fast - #chunk)
      else
        job.budget = (job.budget or 0) + dt * cps()
        local n = math.floor(job.budget)
        if n < 1 then return end
        job.budget = job.budget - n
        chunk, nk = take(op.ins, job.k, n)
      end
      job.k = nk
      set_text(buf, job.row, job.col, job.row, job.col, chunk)
      job.row, job.col = U.advance(job.row, job.col, chunk)
      job.shift = job.shift + #chunk
      job.typed = job.typed + #chunk
      job.mark = api.nvim_buf_set_extmark(buf, ns_typed, job.start_row, job.start_col,
        { id = job.mark, end_row = job.row, end_col = job.col, hl_group = 'PairupTyped' })
      job.follow(job.row, job.col)
    end
  end

  local last = vim.uv.hrtime()
  job.timer = vim.uv.new_timer()
  job.timer:start(0, 16, vim.schedule_wrap(function()
    if M.current ~= job then return end
    local now = vim.uv.hrtime()
    local dt = (now - last) / 1e9
    last = now
    if not S.playing then return end
    local ok, err = pcall(tick, math.min(dt, 0.25))
    if not ok then
      U.log('typer error: ' .. tostring(err))
      return finish({ ok = false, reason = 'error', message = tostring(err) })
    end
    if M.current == job then job.tick_seen = vim.b[buf].changedtick end
  end))
  next_op()
  return job
end

--- Type everything that's left instantly.
function M.skip()
  local job = M.current
  if not job then return false end
  job.tick_lock = true
  local buf = job.buf
  api.nvim_buf_clear_namespace(buf, ns_del, 0, -1)
  -- finish current op
  if job.op then
    local op = job.op
    if job.phase == 'del' then
      local er, ec = U.advance(job.row, job.col, op.del)
      set_text(buf, job.row, job.col, er, ec, '')
      job.shift = job.shift - #op.del
      job.k = 1
    end
    local rest = op.ins:sub(job.k)
    if #rest > 0 then
      set_text(buf, job.row, job.col, job.row, job.col, rest)
      job.shift = job.shift + #rest
      job.typed = job.typed + #rest
    end
  end
  -- remaining ops
  local base_text = U.buf_text(buf)
  local rest_ops, shift0 = {}, nil
  for k = job.i + 1, #job.ops do rest_ops[#rest_ops + 1] = job.ops[k] end
  if #rest_ops > 0 then
    -- offsets are in original coordinates; translate by the shift so far
    shift0 = job.shift
    local adj = {}
    for _, op in ipairs(rest_ops) do
      adj[#adj + 1] = { off = op.off + shift0 + (job.base or 0), del = op.del, ins = op.ins }
      job.typed = job.typed + #op.ins
    end
    local new_text = M.apply_ops(base_text, adj)
    api.nvim_buf_set_lines(buf, 0, -1, false, U.split_lines(new_text))
  end
  job.finish({ ok = true, reason = 'done' })
  return true
end

--- Abort the current job and restore the buffer.
function M.abort(reason, message)
  local job = M.current
  if not job then return false end
  job.tick_lock = true
  api.nvim_buf_set_lines(job.buf, 0, -1, false, job.snapshot)
  api.nvim_buf_clear_namespace(job.buf, ns_typed, 0, -1)
  vim.bo[job.buf].modified = job.was_modified
  job.finish({ ok = false, reason = reason or 'interrupted', message = message })
  return true
end

return M
