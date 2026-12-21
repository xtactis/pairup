-- Window management: one tab per repository; in each tab
--   [ main (agent edits here) | reference splits (reads) | plan + activity panels ]
local S = require('pairup.state')
local U = require('pairup.util')
local api = vim.api

local M = {}
M.max_refs = 2
M.panel_width = 52
local tabs = {}   -- root -> { tab, main, refs = { {win, path, used, pinned} }, plan, log }
local use_counter = 0
local ns_focus = api.nvim_create_namespace('pairup_focus')

local function valid(w) return w and api.nvim_win_is_valid(w) end

local function panel_opts(win)
  local wo = vim.wo[win]
  wo.number, wo.relativenumber, wo.signcolumn = false, false, 'no'
  wo.foldcolumn, wo.spell, wo.list, wo.cursorline = '0', false, false, false
  wo.wrap, wo.linebreak, wo.winfixwidth = true, true, true
  wo.colorcolumn = ''
  wo.fillchars = 'eob: '
  wo.statusline = ' '
end

local function in_tab(t, fn)
  if api.nvim_get_current_tabpage() ~= t.tab then api.nvim_set_current_tabpage(t.tab) end
  return fn()
end

-- Tour mode adds a notes window (the current stop's explanation) between the
-- plan and the activity log, and a diagram window on top when there is one.
local function add_notes(t)
  local ui = require('pairup.ui')
  local cur = api.nvim_get_current_win()
  api.nvim_set_current_win(t.log)
  vim.cmd('aboveleft split')
  t.notes = api.nvim_get_current_win()
  api.nvim_win_set_buf(t.notes, require('pairup.tour').notes_buf())
  panel_opts(t.notes)
  vim.wo[t.notes].conceallevel = 2
  api.nvim_win_set_height(t.log, 5)
  vim.wo[t.log].winfixheight = true
  if valid(cur) then api.nvim_set_current_win(cur) end
  M.fit(t)
  ui.render()
end

function M.ensure_panels(t)
  local want_notes = S.mode == 'tour'
  if valid(t.plan) and valid(t.log) then
    if want_notes and not valid(t.notes) then in_tab(t, function() add_notes(t) end) end
    return
  end
  local ui = require('pairup.ui')
  in_tab(t, function()
    local cur = api.nvim_get_current_win()
    for _, w in ipairs({ t.plan, t.log, t.notes, t.diagram }) do
      if valid(w) and #api.nvim_tabpage_list_wins(t.tab) > 1 then api.nvim_win_close(w, true) end
    end
    t.notes, t.diagram = nil, nil
    vim.cmd('botright vsplit')
    t.plan = api.nvim_get_current_win()
    api.nvim_win_set_buf(t.plan, ui.plan_buf())
    api.nvim_win_set_width(t.plan, M.panel_width)
    vim.cmd('belowright split')
    t.log = api.nvim_get_current_win()
    api.nvim_win_set_buf(t.log, ui.log_buf())
    panel_opts(t.plan)
    panel_opts(t.log)
    api.nvim_win_set_height(t.plan, math.max(8, math.floor(vim.o.lines / 3)))
    vim.wo[t.plan].winfixheight = true
    if want_notes then add_notes(t) end
    if valid(cur) then api.nvim_set_current_win(cur) end
  end)
end

--- Tour mode: size the outline to its content so the notes get the room.
function M.fit(t)
  t = t or M.current()
  if not t or S.mode ~= 'tour' or not valid(t.plan) then return end
  -- status, blank, title, items, blank, key legend
  local want = math.max(5, math.min(#S.plan + 5, math.floor(vim.o.lines / 4)))
  api.nvim_win_set_height(t.plan, want)
  if valid(t.log) then api.nvim_win_set_height(t.log, 5) end
end

function M.current()
  for _, t in pairs(tabs) do
    if api.nvim_tabpage_is_valid(t.tab) then return t end
  end
end

function M.diagram_win()
  local t = M.current()
  return t and valid(t.diagram) and t.diagram or nil
end

--- Show (or resize) the diagram window above the plan; widens the panel column to fit.
function M.ensure_diagram(width, height, title)
  local t = M.current()
  if not t then return end
  M.ensure_panels(t)
  in_tab(t, function()
    local cur = api.nvim_get_current_win()
    if not valid(t.diagram) then
      api.nvim_set_current_win(t.plan)
      vim.cmd('aboveleft split')
      t.diagram = api.nvim_get_current_win()
      api.nvim_win_set_buf(t.diagram, require('pairup.tour').diagram_buf())
      panel_opts(t.diagram)
      vim.wo[t.diagram].wrap = false
      vim.wo[t.diagram].sidescrolloff = 4
      vim.wo[t.diagram].winfixheight = true
    end
    vim.wo[t.diagram].winbar = '%#PairupWinbar# ◇ ' .. ((title and title ~= '') and title:gsub('%%', '%%%%') or 'diagram')
    local w = math.max(M.panel_width, math.min(width + 2, math.floor(vim.o.columns * 0.5)))
    api.nvim_win_set_width(t.diagram, w)
    api.nvim_win_set_height(t.diagram, math.max(6, math.min(height + 1, math.floor(vim.o.lines * 0.4))))
    if valid(cur) then api.nvim_set_current_win(cur) end
  end)
  M.fit(t)
end

local function is_panel(t, w)
  if w == t.plan or w == t.log or w == t.notes or w == t.diagram then return true end
  for _, r in ipairs(t.refs) do if r.win == w then return true end end
  -- floating windows don't count
  return api.nvim_win_get_config(w).relative ~= ''
end

function M.ensure_tab(root)
  local t = tabs[root]
  if t and api.nvim_tabpage_is_valid(t.tab) then
    M.ensure_panels(t)
    return t
  end
  -- take over the current tab only if it's empty (fresh nvim); never rearrange the user's work
  local wins = vim.tbl_filter(function(w) return api.nvim_win_get_config(w).relative == '' end,
    api.nvim_tabpage_list_wins(0))
  local b = api.nvim_win_get_buf(wins[1])
  local empty = #wins == 1 and api.nvim_buf_get_name(b) == '' and not vim.bo[b].modified
      and api.nvim_buf_line_count(b) == 1 and api.nvim_buf_get_lines(b, 0, 1, false)[1] == ''
  if not empty then vim.cmd('tabnew') end
  vim.cmd('tcd ' .. vim.fn.fnameescape(root))
  t = { tab = api.nvim_get_current_tabpage(), main = api.nvim_get_current_win(), refs = {}, root = root }
  tabs[root] = t
  M.ensure_panels(t)
  return t
end

local function ensure_main(t)
  if valid(t.main) then return t.main end
  for _, w in ipairs(api.nvim_tabpage_list_wins(t.tab)) do
    if not is_panel(t, w) then t.main = w; return w end
  end
  in_tab(t, function()
    api.nvim_set_current_win(t.plan)
    vim.cmd('topleft vsplit')
    t.main = api.nvim_get_current_win()
  end)
  return t.main
end

local function winbar(win, text)
  vim.wo[win].winbar = '%#PairupWinbar# ' .. text:gsub('%%', '%%%%')
end

local function prune_refs(t)
  t.refs = vim.tbl_filter(function(r) return valid(r.win) end, t.refs)
end

--- Bring `path` up in the tab's main window; returns win, buf.
function M.show_main(path, opts)
  opts = opts or {}
  local t = M.ensure_tab(U.root_of(path))
  return in_tab(t, function()
    local win = ensure_main(t)
    local buf = opts.buf or U.file_buf(path)
    local prev = api.nvim_win_get_buf(win)
    if prev ~= buf then
      api.nvim_win_set_buf(win, buf)
      -- keep the file we just left on screen as context, like a person would
      local prev_name = api.nvim_buf_get_name(prev)
      if opts.keep_prev ~= false and prev_name ~= '' and vim.bo[prev].buftype == '' and vim.uv.fs_stat(prev_name)
          and U.root_of(prev_name) == t.root then
        local cur = api.nvim_get_current_win()
        M.show_ref(prev_name, vim.fn.line('.', win), nil, nil, 'previous file', false)
        if api.nvim_win_is_valid(cur) then api.nvim_set_current_win(cur) end
      end
    end
    -- the file is being edited now, so its reference split is redundant
    prune_refs(t)
    for i = #t.refs, 1, -1 do
      if t.refs[i].path == path then
        pcall(api.nvim_win_close, t.refs[i].win, true)
        table.remove(t.refs, i)
      end
    end
    vim.wo[win].scrolloff = 8
    winbar(win, '✎ ' .. U.relpath(path))
    api.nvim_set_current_win(win)
    return win, buf
  end)
end

function M.follow(win, buf, row, col)
  if valid(win) and api.nvim_win_get_buf(win) == buf then
    pcall(api.nvim_win_set_cursor, win, { row + 1, col })
  end
end

local function highlight(buf, s, e, sign_only)
  api.nvim_buf_clear_namespace(buf, ns_focus, 0, -1)
  if not s then return end
  local n = api.nvim_buf_line_count(buf)
  s, e = math.max(1, s), math.min(n, e or s)
  for l = s, math.min(e, s + 800) do
    api.nvim_buf_set_extmark(buf, ns_focus, l - 1, 0, {
      line_hl_group = (not sign_only) and 'PairupFocus' or nil, sign_text = '▍', sign_hl_group = 'PairupFocusSign',
    })
  end
end

local function view(win, line)
  api.nvim_win_call(win, function()
    pcall(api.nvim_win_set_cursor, win, { line, 0 })
    vim.fn.winrestview({ topline = math.max(1, line - 3) })
  end)
end

--- Show `path` in a reference split with lines [s, e] highlighted.
function M.show_ref(path, top, s, e, why, pin)
  local t = M.ensure_tab(U.root_of(path))
  return in_tab(t, function()
    local buf = U.file_buf(path)
    local main = ensure_main(t)
    if api.nvim_win_get_buf(main) == buf then
      highlight(buf, s, e)
      view(main, top)
      return main
    end
    prune_refs(t)
    use_counter = use_counter + 1
    local ref
    for _, r in ipairs(t.refs) do if r.path == path then ref = r end end
    if not ref then
      if #t.refs < M.max_refs then
        api.nvim_set_current_win(#t.refs == 0 and main or t.refs[#t.refs].win)
        vim.cmd(#t.refs == 0 and 'rightbelow vsplit' or 'belowright split')
        ref = { win = api.nvim_get_current_win() }
        table.insert(t.refs, ref)
        vim.cmd('wincmd =')
      else
        table.sort(t.refs, function(a, b)
          if a.pinned ~= b.pinned then return not a.pinned end
          return a.used < b.used
        end)
        ref = t.refs[1]
      end
      ref.pinned = false
    end
    ref.path, ref.used = path, use_counter
    if pin then ref.pinned = true end
    api.nvim_win_set_buf(ref.win, buf)
    vim.wo[ref.win].signcolumn = 'yes:1'
    winbar(ref.win, (ref.pinned and '📌 ' or '📖 ') .. U.relpath(path) .. (why and why ~= '' and ('  — ' .. why) or ''))
    highlight(buf, s, e)
    view(ref.win, top)
    api.nvim_set_current_win(ref.win)
    return ref.win
  end)
end

--- Tour mode: open `path` in the main window with lines [s, e] highlighted.
--- opts.buf: show this buffer instead of the file (a deleted file's old text);
--- opts.review: the stop carries review marks, so the range gets just a sign (the
--- diff colours stay readable) and the window a second sign column.
function M.show_stop(path, s, e, label, opts)
  opts = opts or {}
  -- earlier stops are a keypress away (previous stop), so the code gets the room
  local win, buf = M.show_main(path, { keep_prev = false, buf = opts.buf })
  winbar(win, '📖 ' .. label)
  vim.wo[win].signcolumn = opts.review and 'yes:2' or 'auto'
  highlight(buf, s, e, opts.review)
  view(win, s)
  return win, buf
end

function M.tabs() return tabs end

function M.reset()
  tabs = {}
end

return M
