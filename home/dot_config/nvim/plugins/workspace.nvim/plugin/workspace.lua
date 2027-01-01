if vim.g.loaded_workspace_nvim then
  return
end
vim.g.loaded_workspace_nvim = 1

vim.api.nvim_create_user_command("WorkspaceLoad", function(opts)
  local ws = require("workspace")
  local state, err = ws.load(opts.fargs[1] or opts.args)
  if not state then
    vim.notify(("workspace.nvim: %s"):format(err or "failed to load workspace"), vim.log.levels.ERROR)
    return
  end
  vim.notify(
    ("workspace.nvim: loaded %s (%d folder%s)"):format(
      state.name or state.file or "",
      #state.folders,
      #state.folders == 1 and "" or "s"
    ),
    vim.log.levels.INFO
  )
end, {
  nargs = 1,
  complete = "file",
  desc = "Load a VS Code .code-workspace file",
})

vim.api.nvim_create_user_command("WorkspaceClear", function()
  require("workspace").clear()
  vim.notify("workspace.nvim: workspace cleared", vim.log.levels.INFO)
end, {
  desc = "Clear the currently loaded workspace",
})

vim.api.nvim_create_user_command("WorkspaceInfo", function()
  require("workspace").info()
end, {
  desc = "Show current workspace summary",
})

vim.api.nvim_create_user_command("WorkspaceSelect", function()
  require("workspace").select()
end, {
  desc = "Select and load a .code-workspace file",
})
