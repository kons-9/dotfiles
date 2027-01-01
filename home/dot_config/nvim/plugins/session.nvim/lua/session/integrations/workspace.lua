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

---@return string|nil
function M.get_current_file()
  local ws = load_workspace_module()
  if not ws or type(ws.current) ~= "function" then
    return nil
  end
  local ok, state = pcall(ws.current)
  if not ok or type(state) ~= "table" then
    return nil
  end
  if type(state.file) ~= "string" or state.file == "" then
    return nil
  end
  return state.file
end

---@param file_path string|nil
---@return boolean, string|nil
function M.restore_file(file_path)
  if type(file_path) ~= "string" or file_path == "" then
    return true, nil
  end
  local ws = load_workspace_module()
  if not ws or type(ws.load) ~= "function" then
    return false, "workspace.nvim is not available"
  end
  local ok, state, err = pcall(ws.load, file_path)
  if not ok then
    return false, tostring(state)
  end
  if not state then
    return false, err or ("failed to load workspace: " .. file_path)
  end
  return true, nil
end

return M
