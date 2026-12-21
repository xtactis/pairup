if vim.g.loaded_pairup then return end
vim.g.loaded_pairup = true

local function p() return require('pairup') end
local cmd = vim.api.nvim_create_user_command

-- setup() runs with defaults unless the user called it from their config; it
-- also starts listening for `pairup mcp`, so agents can find this editor
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    if not vim.g.pairup_setup_done then p().setup(vim.g.pairup_config or {}) end
  end,
})

cmd('Pairup', function(o) p().claim(o.args) end, { nargs = '?', desc = 'Attach a pairup session waiting for an editor' })
cmd('PairupPlay', function() p().play() end, {})
cmd('PairupPause', function() p().pause() end, {})
cmd('PairupToggle', function() p().toggle() end, {})
cmd('PairupAsk', function(o) if o.range > 0 then p().ask_range(o.line1, o.line2) else p().ask() end end,
  { range = true, desc = 'Pause and chat with the agent; a range attaches those lines' })
cmd('PairupContinue', function() p().continue() end, {})
cmd('PairupSkip', function() p().skip() end, { desc = 'Type the current edit instantly' })
cmd('PairupFaster', function() p().faster() end, { desc = 'Double the typing speed' })
cmd('PairupNormalSpeed', function() p().normal_speed() end, {})
cmd('PairupSpeed', function(o) p().speed(o.args) end, { nargs = '?' })
cmd('PairupTrail', function() p().trail() end, { desc = 'Quickfix list of files the agent read/edited' })
cmd('PairupDecisions', function() p().decisions() end, {})
cmd('PairupBrief', function() p().brief() end, { desc = 'The brief the agent works from' })
cmd('PairupNext', function() p().next() end, { desc = 'Tour: next stop' })
cmd('PairupPrev', function() p().prev() end, { desc = 'Tour: previous stop' })
cmd('PairupTour', function(o) p().switch_mode('tour', o.args ~= '' and o.args or nil) end,
  { nargs = '?', desc = 'Switch to tour mode: the agent explains code' })
cmd('PairupImplement', function(o) p().switch_mode('implement', o.args) end,
  { nargs = '?', desc = 'Switch to implement mode' })
cmd('PairupEnd', function() p().end_session() end, { desc = 'End the pairup session (the agent stops)' })
cmd('PairupHelp', function() p().help() end, {})
