if vim.g.loaded_pairup then return end
vim.g.loaded_pairup = true

local function p() return require('pairup') end
local cmd = vim.api.nvim_create_user_command

-- setup() runs with defaults unless the user called it from their config
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    if not vim.g.pairup_setup_done then p().setup(vim.g.pairup_config or {}) end
  end,
})

local function model_complete()
  local out
  p().agent().list_models(function(m) out = m end)
  return out or {}
end

cmd('Pairup', function(o) p().start(o.args) end, { nargs = '?', desc = 'Open a pairup session (latest handoff by default)' })
cmd('PairupPlay', function() p().play() end, {})
cmd('PairupPause', function() p().pause() end, {})
cmd('PairupToggle', function() p().toggle() end, {})
cmd('PairupAsk', function() p().ask() end, { desc = 'Pause and chat with the agent' })
cmd('PairupContinue', function() p().continue() end, {})
cmd('PairupSkip', function() p().skip() end, { desc = 'Type the current edit instantly' })
cmd('PairupFaster', function() p().faster() end, { desc = 'Double the typing speed' })
cmd('PairupNormalSpeed', function() p().normal_speed() end, {})
cmd('PairupSpeed', function(o) p().speed(o.args) end, { nargs = '?' })
cmd('PairupTrail', function() p().trail() end, { desc = 'Quickfix list of files the agent read/edited' })
cmd('PairupDecisions', function() p().decisions() end, {})
cmd('PairupNext', function() p().next() end, { desc = 'Tour: next stop' })
cmd('PairupPrev', function() p().prev() end, { desc = 'Tour: previous stop' })
cmd('PairupTour', function(o) p().switch_mode('tour', o.args ~= '' and o.args or nil) end,
  { nargs = '?', desc = 'Switch to tour mode: the agent explains code' })
cmd('PairupImplement', function(o) p().switch_mode('implement', o.args) end,
  { nargs = '?', desc = 'Switch to implement mode' })
cmd('PairupBack', function() p().back() end, { desc = 'Send a summary back to the design session' })
cmd('PairupStop', function() p().stop() end, { desc = 'Kill the agent process' })
cmd('PairupHelp', function() p().help() end, {})
cmd('PairupModel', function(o) p().model(o.args) end, { nargs = '?', complete = model_complete })
cmd('ChooseModel', function(o) p().model(o.args) end, { nargs = '?', complete = model_complete })
