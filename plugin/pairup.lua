if vim.g.loaded_pairup then return end
vim.g.loaded_pairup = true

local function p() return require('pairup') end
local cmd = vim.api.nvim_create_user_command

-- setup() runs lazily with defaults unless the user called it from their config
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    if not vim.g.pairup_setup_done then p().setup(vim.g.pairup_config or {}) end
  end,
})

cmd('Pairup', function(o) p().start(o.args) end, { nargs = '?', desc = 'Open a pairup session (latest handoff by default)' })
cmd('PairupPlay', function() p().play() end, {})
cmd('PairupPause', function() p().pause() end, {})
cmd('PairupToggle', function() p().toggle() end, {})
cmd('PairupAsk', function() p().ask() end, { desc = 'Pause and chat with the agent' })
cmd('PairupContinue', function() p().continue() end, {})
cmd('PairupSkip', function() p().skip() end, { desc = 'Type the current edit instantly' })
cmd('PairupSpeed', function(o) p().speed(o.args) end, { nargs = '?' })
cmd('PairupTrail', function() p().trail() end, { desc = 'Quickfix list of files the agent read/edited' })
cmd('PairupDecisions', function() p().decisions() end, {})
cmd('PairupStop', function() p().stop() end, { desc = 'Kill the agent process' })
cmd('PairupModel', function(o) p().model(o.args) end, {
  nargs = '?',
  complete = function() return { 'opus', 'sonnet', 'haiku', 'fable', 'claude-opus-5-5', 'claude-sonnet-5-5', 'claude-fable-5-2' } end,
})
-- the requested spelling
cmd('ChooseModel', function(o) p().model(o.args) end, { nargs = '?' })
