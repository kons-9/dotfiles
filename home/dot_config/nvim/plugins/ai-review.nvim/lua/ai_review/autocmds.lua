-- Neovim autocmds (WorkspaceChanged, FocusGained checktime) and User event emission.

local M = {}

local configured = false
local refreshing = false

--- Emit the `User AiReviewUpdated` event.
function M.emit_updated()
  pcall(vim.api.nvim_exec_autocmds, "User", {
    pattern = "AiReviewUpdated",
    modeline = false,
  })
end

--- Register plugin autocmds in the `AiReview` augroup.
---@param opts? { auto_refresh?: boolean, on_workspace_changed?: fun() }
function M.configure(opts)
  opts = opts or {}
  local group = vim.api.nvim_create_augroup("AiReview", { clear = true })

  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "WorkspaceChanged",
    callback = function()
      if type(opts.on_workspace_changed) == "function" then
        opts.on_workspace_changed()
      end
      M.emit_updated()
    end,
  })

  if opts.auto_refresh ~= false then
    vim.api.nvim_create_autocmd("FocusGained", {
      group = group,
      callback = function()
        if refreshing then
          return
        end
        refreshing = true
        pcall(vim.cmd, "silent! checktime")
        M.emit_updated()
        refreshing = false
      end,
    })
  end

  configured = true
end

--- Ensure autocmds are registered (idempotent).
---@param opts? { auto_refresh?: boolean, on_workspace_changed?: fun() }
function M.ensure(opts)
  if not configured then
    M.configure(opts)
  end
end

return M
