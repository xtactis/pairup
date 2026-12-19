-- nvim --headless -l tests/test_diff.lua
vim.opt.rtp:prepend(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h'))
local T = require('pairup.typer')

local fails = 0
local function check(old, new)
  local ops = T.diff_ops(old, new)
  local got = T.apply_ops(old, ops)
  if got ~= new then
    fails = fails + 1
    print(('FAIL\n old=%q\n new=%q\n got=%q\n ops=%s'):format(old, new, got, vim.inspect(ops)))
  end
  for _, op in ipairs(ops) do
    assert(op.off >= 0 and op.off + #op.del <= #old, 'op out of range: ' .. vim.inspect({ old, new, op }))
  end
  return ops
end

local cases = {
  { '', '' }, { '', 'x' }, { 'x', '' }, { 'a\nb', 'a' }, { 'a', 'a\nb' }, { 'a\nb', 'a\nb\nc' },
  { 'a\nb\nc', 'b\nc' }, { 'a\nb\nc', 'a\nc' }, { 'foo(x)', 'foo(x, y)' }, { '\n', '' }, { '', '\n' },
  { 'a\n', 'a' }, { 'a', 'a\n' }, { 'line1\nline2\nline3\nline4', 'line1\nLINE2\nline3\nline4\nline5' },
  { 'čšž\nđ', 'čsž\nđx' }, { 'αβγ', 'αγ' }, { '\n\n\n', '\n' }, { 'x\n\ny', 'x\ny\n' },
}
for _, c in ipairs(cases) do check(c[1], c[2]) end

-- minimality: a one-word change in a long function yields one small op
local ops = check('local function f(a)\n  return a + 1\nend\n', 'local function f(a)\n  return a + 2\nend\n')
assert(#ops == 1 and ops[1].del == '1' and ops[1].ins == '2', vim.inspect(ops))

-- randomised
math.randomseed(42)
local alpha = { 'a', 'b', '\n', ' ', 'č', '\n', 'x' }
local function rnd(n)
  local t = {}
  for i = 1, n do t[i] = alpha[math.random(#alpha)] end
  return table.concat(t)
end
for _ = 1, 3000 do
  local a = rnd(math.random(0, 30))
  local b
  if math.random() < 0.5 then
    -- mutate a
    local i = math.random(0, #a)
    b = a:sub(1, i) .. rnd(math.random(0, 5)) .. a:sub(i + math.random(0, 4) + 1)
    if not vim.str_utfindex(b) then b = a end
  else
    b = rnd(math.random(0, 30))
  end
  local okb = pcall(vim.str_utfindex, b)
  if okb then check(a, b) end
end

print(fails == 0 and 'diff ok' or ('diff FAILED: ' .. fails))
os.exit(fails == 0 and 0 or 1)
