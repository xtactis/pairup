-- Permission prompts for tools the agent's permission settings don't already allow.
local S = require('pairup.state')
local U = require('pairup.util')
local api = vim.api

local M = {}
local queue, active = {}, nil

local function describe(req)
  local inp = req.input or {}
  local lines = { ('Allow %s?'):format(req.display_name or req.tool_name), '' }
  if inp.command then
    vim.list_extend(lines, vim.tbl_map(function(l) return '  $ ' .. l end, U.split_lines(inp.command)))
    if inp.description then vim.list_extend(lines, { '', '  ' .. inp.description }) end
  else
    vim.list_extend(lines, U.split_lines(vim.inspect(inp)))
  end
  if req.decision_reason or req.reason then
    vim.list_extend(lines, { '', '  (' .. tostring(req.decision_reason or req.reason) .. ')' })
  end
  return lines
end

local show

local function done(resp)
  local a = active
  active = nil
  if a.win and api.nvim_win_is_valid(a.win) then api.nvim_win_close(a.win, true) end
  require('pairup.ui').event(resp.behavior == 'allow' and '✓' or '✗',
    ('%s %s'):format(resp.behavior == 'allow' and 'allowed' or 'denied', a.req.tool_name), 'PairupTool')
  a.respond(resp)
  if #queue > 0 then show(table.remove(queue, 1)) end
end

show = function(item)
  active = item
  local req = item.req
  local lines = describe(req)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local w = math.min(100, math.max(40, math.floor(vim.o.columns * 0.6)))
  local h = math.min(#lines, 20)
  item.win = api.nvim_open_win(buf, true, {
    relative = 'editor', row = math.floor((vim.o.lines - h) / 2), col = math.floor((vim.o.columns - w) / 2),
    width = w, height = h, border = 'rounded', style = 'minimal',
    title = ' agent wants to run ', title_pos = 'center',
    footer = ' y allow · a always · n deny · m deny with message ', footer_pos = 'center',
  })
  vim.wo[item.win].wrap = true
  local input = U.obj(req.input)
  local o = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set('n', 'y', function() done({ behavior = 'allow', updatedInput = input }) end, o)
  vim.keymap.set('n', 'a', function()
    local r = { behavior = 'allow', updatedInput = input }
    if req.permission_suggestions and #req.permission_suggestions > 0 then
      r.updatedPermissions = req.permission_suggestions
    end
    done(r)
  end, o)
  vim.keymap.set('n', 'n', function() done({ behavior = 'deny', message = 'The user denied this tool call.' }) end, o)
  vim.keymap.set('n', 'm', function()
    vim.ui.input({ prompt = 'Reason for the agent: ' }, function(msg)
      if not active or active ~= item then return end
      done({ behavior = 'deny', message = 'The user denied this tool call: ' .. (msg or '') })
    end)
  end, o)
  vim.keymap.set('n', '<Esc>', function() end, o) -- don't lose the prompt by accident
  vim.keymap.set('n', 'q', function() end, o)
end

--- req = can_use_tool request; respond(resp_table)
function M.request(req, respond)
  if S.auto_approve then
    return respond({ behavior = 'allow', updatedInput = U.obj(req.input) })
  end
  local item = { req = req, respond = respond }
  if active then table.insert(queue, item) else show(item) end
end

--- Re-show the prompt if the user navigated away from it.
function M.focus()
  if active and active.win and api.nvim_win_is_valid(active.win) then api.nvim_set_current_win(active.win) end
end

return M
