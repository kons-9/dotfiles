local fs = vim.fs
local this_file = debug.getinfo(1, "S").source:sub(2)
local test_dir = fs.dirname(vim.fn.fnamemodify(this_file, ":p"))
local root = fs.dirname(test_dir)
-- Node-driven tests pass the config root before redirecting the child's XDG paths.
local config = vim.env.CHAT_BRIDGE_TEST_CONFIG or (vim.env.CHAT_BRIDGE_TEST_APPLIED == "1"
  and vim.fn.stdpath("config") or fs.joinpath(root, "home", "dot_config", "nvim"))
local runtime = fs.joinpath(config, "plugins", "agent-chat.nvim")
assert(vim.uv.fs_stat(fs.joinpath(runtime, "plugin", "agent_chat.lua")), "AgentChat runtime not found: " .. runtime)
vim.opt.rtp:prepend(config)
vim.opt.rtp:prepend(runtime)
vim.g.mapleader = " "

local M = { root = root }

function M.setup_buffer_keymaps()
  require("agent_chat.ui.keymap_hooks").setup(require("keymapping.agent_chat").buffer)
end

function M.setup_global_keymaps()
  require("keymapping.agent_chat").setup()
end

return M
