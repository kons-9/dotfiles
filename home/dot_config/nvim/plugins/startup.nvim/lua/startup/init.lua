local layout = require("startup.core.layout")
local mru = require("startup.mru")
local buffer = require("startup.buffer")

local M = {}

local AUGROUP = "Startup"

local DEFAULT_CONFIG = {
  header = nil,
  actions = nil,
  mru_limit = 5,
  auto_open = true,
}

local config = vim.tbl_extend("force", {}, DEFAULT_CONFIG)

--- Check whether Neovim started with no file args and an empty unnamed buffer.
---@return boolean
function M.should_auto_open()
  if vim.fn.argc(-1) ~= 0 then
    return false
  end
  return buffer.is_empty_unnamed_buf(vim.api.nvim_get_current_buf())
end

--- Configure startup.
---@param opts? { header?: string[], actions?: table[], mru_limit?: integer, auto_open?: boolean }
function M.setup(opts)
  opts = opts or {}
  local auto_open = DEFAULT_CONFIG.auto_open
  if opts.auto_open ~= nil then
    auto_open = opts.auto_open
  end

  config = {
    header = opts.header,
    actions = opts.actions,
    mru_limit = opts.mru_limit ~= nil and opts.mru_limit or DEFAULT_CONFIG.mru_limit,
    auto_open = auto_open,
  }

  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })
  if config.auto_open then
    vim.api.nvim_create_autocmd("VimEnter", {
      group = group,
      callback = function()
        if M.should_auto_open() then
          M.open()
        end
      end,
    })
  end
end

--- Open the startup dashboard in the current window.
---@param opts? { header?: string[], actions?: table[], mru_limit?: integer, oldfiles?: string[], cwd?: string }
---@return integer buf
---@return table model
function M.open(opts)
  opts = opts or {}
  local header = opts.header ~= nil and opts.header or config.header
  local actions = opts.actions ~= nil and opts.actions or config.actions
  local mru_limit = opts.mru_limit ~= nil and opts.mru_limit or config.mru_limit

  local collected = mru.collect({
    limit = mru_limit,
    oldfiles = opts.oldfiles,
    cwd = opts.cwd,
  })

  local model = layout.build({
    header = header,
    actions = actions,
    mru_cwd = collected.mru_cwd,
    mru_all = collected.mru_all,
    cwd = collected.cwd,
  })

  local buf = buffer.render(model)
  return buf, model
end

--- Move cursor to the next startup item in the given (or current) startup buffer.
---@param buf? integer
function M.move_next(buf)
  buffer.move_next(buf)
end

--- Move cursor to the previous startup item in the given (or current) startup buffer.
---@param buf? integer
function M.move_prev(buf)
  buffer.move_prev(buf)
end

--- Move cursor to the first startup item in the given (or current) startup buffer.
---@param buf? integer
function M.move_first(buf)
  buffer.move_first(buf)
end

--- Move cursor to the last startup item in the given (or current) startup buffer.
---@param buf? integer
function M.move_last(buf)
  buffer.move_last(buf)
end

--- Activate the startup item on the cursor line in the given (or current) startup buffer.
---@param buf? integer
function M.activate(buf)
  buffer.activate(buf)
end

--- Opt-in binding of action and MRU shortcut keys on a startup buffer.
---@param buf? integer
function M.bind_item_keys(buf)
  buffer.bind_item_keys(buf)
end

return M
