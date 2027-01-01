local api = vim.api
local notify = require("wezterm_notify")
local sent, fallback

local function reset()
  sent, fallback = {}, {}
  vim.env.WEZTERM_PANE = "0"
  vim.env.TERM_PROGRAM = nil
  vim.env.TMUX = nil
  api.nvim_list_uis = function() return { { chan = 1 } } end
  api.nvim_get_chan_info = function() return { client = { name = "nvim-tui" } } end
  api.nvim_ui_send = function(payload) sent[#sent + 1] = payload end
  vim.notify = function(message, level, opts)
    fallback[#fallback + 1] = { message, level, opts.title }
  end
end

reset()
notify.show("完了;\7\27\\\0\127\nOK", "Test;Title")
assert(sent[1] == "\27]777;notify;Test Title;完了   \\   OK\27\\", vim.inspect(sent))
assert(#sent == 1 and #fallback == 0)

reset()
vim.env.WEZTERM_PANE = nil
vim.env.TERM_PROGRAM = "WezTerm"
notify.show("完了")
assert(sent[1] == "\27]777;notify;Neovim;完了\27\\")
assert(#fallback == 0)

local unsupported = {
  other_terminal = function() vim.env.WEZTERM_PANE = nil end,
  tmux = function() vim.env.TMUX = "/tmp/tmux/session" end,
  old_neovim = function() api.nvim_ui_send = nil end,
  headless = function() api.nvim_list_uis = function() return {} end end,
  gui = function() api.nvim_get_chan_info = function() return { client = { name = "gui" } } end end,
}
for name, configure in pairs(unsupported) do
  reset()
  configure()
  notify.show("keep;\nmessage", "Test")
  assert(#sent == 0, name)
  assert(vim.deep_equal(fallback, { { "keep;\nmessage", vim.log.levels.INFO, "Test" } }), name)
end

reset()
notify.show(nil, nil)
assert(sent[1] == "\27]777;notify;Neovim;\27\\", vim.inspect(sent))
assert(#sent == 1 and #fallback == 0)

reset()
vim.env.WEZTERM_PANE = nil
vim.g.loaded_wezterm_notify_nvim = nil
vim.cmd.runtime("plugin/wezterm_notify.lua")
assert(vim.g.loaded_wezterm_notify_nvim == 1)
vim.cmd.runtime("plugin/wezterm_notify.lua")
vim.cmd("WezTermNotify 通知 テスト")
assert(vim.deep_equal(fallback, { { "通知 テスト", vim.log.levels.INFO, "Neovim" } }))
print("PASS: WezTerm OSC, fallback, and :WezTermNotify")
