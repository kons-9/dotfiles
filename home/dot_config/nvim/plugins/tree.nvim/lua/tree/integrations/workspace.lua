-- Optional workspace.nvim integration for tree.nvim.
-- Resolves multi-root folder lists when a workspace is loaded, or falls back
-- to a single root directory.

local fs = require("tree.integrations.fs")

local M = {}

---@return table|nil
local function load_workspace_module()
  local loaded = package.loaded["workspace"]
  if loaded ~= nil then
    return type(loaded) == "table" and loaded or nil
  end
  local ok, mod = pcall(require, "workspace")
  if not ok or type(mod) ~= "table" then
    return nil
  end
  return mod
end

---@class TreeRoot
---@field name string
---@field path string

---@return TreeRoot[]|nil
function M.get_workspace_roots()
  local ws = load_workspace_module()
  if not ws or type(ws.current) ~= "function" then
    return nil
  end
  local ok, state = pcall(ws.current)
  if not ok or type(state) ~= "table" then
    return nil
  end

  local folders = nil
  if type(ws.get_folders) == "function" then
    local fok, res = pcall(ws.get_folders)
    if fok and type(res) == "table" then
      folders = res
    end
  end
  if not folders and type(state.folders) == "table" then
    folders = state.folders
  end
  if not folders or #folders == 0 then
    return nil
  end

  local roots = {}
  for _, folder in ipairs(folders) do
    if type(folder) == "table" and type(folder.path) == "string" and folder.path ~= "" then
      local p = fs.normalize_path(folder.path)
      local name = (type(folder.name) == "string" and folder.name ~= "") and folder.name or fs.basename(p)
      roots[#roots + 1] = {
        name = name,
        path = p,
      }
    end
  end
  if #roots == 0 then
    return nil
  end
  return roots
end

---@param dir? string
---@return TreeRoot[], boolean is_workspace
function M.resolve_roots(dir)
  if type(dir) == "string" and dir ~= "" then
    local abs = fs.normalize_path(vim.fn.fnamemodify(dir, ":p"))
    return {
      {
        name = fs.basename(abs),
        path = abs,
      },
    }, false
  end

  local ws_roots = M.get_workspace_roots()
  if ws_roots then
    return ws_roots, true
  end

  local cwd = fs.normalize_path(vim.fn.getcwd())
  return {
    {
      name = fs.basename(cwd),
      path = cwd,
    },
  }, false
end

return M
