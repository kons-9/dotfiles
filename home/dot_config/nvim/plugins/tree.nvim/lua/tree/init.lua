-- Public facade for tree.nvim.

local buffer = require("tree.buffer")

local M = {}

---@class TreeConfig
---@field show_hidden boolean
---@field confirm boolean|fun(ops: table[], summary: string): boolean
---@field open_cmd string|nil

---@return TreeConfig
local function default_config()
  return {
    show_hidden = false,
    confirm = true,
    open_cmd = nil,
  }
end

---@type TreeConfig
local config = default_config()

---@param opts? { show_hidden?: boolean, confirm?: boolean|fun(ops: table[], summary: string): boolean, open_cmd?: string|nil }
function M.setup(opts)
  config = vim.tbl_deep_extend("force", default_config(), opts or {})
end

---@param dir? string
---@return integer buf, integer win
function M.open(dir)
  return buffer.open(dir, config)
end

---@param dir? string
function M.toggle(dir)
  buffer.toggle(dir, config)
end

---Open the file or toggle the directory under the cursor.
function M.enter()
  buffer.enter()
end

---Navigate to the parent directory (or workspace root).
function M.parent()
  buffer.parent()
end

---Discard unsaved edits and refresh the current tree buffer from disk.
function M.refresh()
  buffer.refresh()
end

---Close the current tree window.
function M.close()
  buffer.close()
end

---Paste in the current tree buffer (expanding a collapsed directory on linewise put).
function M.paste()
  buffer.paste()
end

---Toggle dotfiles and Git-ignored entries in the current tree buffer.
function M.toggle_hidden()
  buffer.toggle_hidden()
end

---Open the entry under the cursor with the OS default application.
function M.open_external()
  buffer.open_external()
end

---@return TreeConfig
function M.get_config()
  return vim.deepcopy(config)
end

return M
