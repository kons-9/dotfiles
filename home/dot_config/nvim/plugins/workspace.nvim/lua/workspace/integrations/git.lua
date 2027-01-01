local M = {}

---@param path string
---@return string|nil
function M.find_root(path)
  local root = vim.fs.root(path, ".git")
  if not root then
    return nil
  end
  return vim.fs.normalize(root)
end

return M
