local model = require("workspace.core.model")

local M = {}

---@param candidates string[]
---@param on_select fun(choice: string): WorkspaceState|nil, string|nil
function M.select(candidates, on_select)
  if #candidates == 0 then
    vim.notify("workspace.nvim: no .code-workspace files found", vim.log.levels.INFO)
    return
  end

  vim.ui.select(candidates, {
    prompt = "Select workspace:",
    format_item = function(item)
      return ("%s (%s)"):format(model.derive_workspace_name(item), item)
    end,
  }, function(choice)
    if not choice then
      return
    end
    local _, err = on_select(choice)
    if err then
      vim.notify(("workspace.nvim: %s"):format(err), vim.log.levels.ERROR)
    end
  end)
end

---@param state WorkspaceState|nil
---@param folders WorkspaceFolder[]
---@param repos WorkspaceFolder[]
---@return string
function M.format_info(state, folders, repos)
  local lines = {}

  if state then
    lines[#lines + 1] = ("Workspace: %s (%s)"):format(state.name or "", state.file or "")
    lines[#lines + 1] = ("Folders (%d):"):format(#folders)
  else
    lines[#lines + 1] = "Workspace: (none loaded; fallback to cwd)"
    lines[#lines + 1] = ("Folders (%d):"):format(#folders)
  end

  for _, folder in ipairs(folders) do
    if folder.git_root then
      lines[#lines + 1] = ("  - %s: %s [git: %s]"):format(folder.name, folder.path, folder.git_root)
    else
      lines[#lines + 1] = ("  - %s: %s"):format(folder.name, folder.path)
    end
  end

  lines[#lines + 1] = ("Git repos: %d"):format(#repos)

  return table.concat(lines, "\n")
end

---@param state WorkspaceState|nil
---@param folders WorkspaceFolder[]
---@param repos WorkspaceFolder[]
---@return string
function M.show_info(state, folders, repos)
  local summary = M.format_info(state, folders, repos)
  vim.notify(summary, vim.log.levels.INFO)
  return summary
end

return M
