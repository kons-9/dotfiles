-- workspace.nvim integration adapter (`workspace.get_repos()` with cwd git root fallback).

local git = require("ai_review.integrations.git")

local M = {}

--- Normalize workspace repo entries into deduplicated `{ name = string, root = string }[]`.
---@param raw_repos table[]
---@return { name: string, root: string }[]
function M.normalize_repos(raw_repos)
  local result = {}
  local seen = {}
  local is_win = vim.fn.has("win32") == 1

  for _, entry in ipairs(raw_repos) do
    local candidate_path = nil
    local candidate_name = nil
    if type(entry) == "string" then
      candidate_path = entry
    elseif type(entry) == "table" then
      candidate_path = entry.root or entry.path or entry.dir
      candidate_name = entry.name
    end

    if type(candidate_path) == "string" and candidate_path ~= "" then
      local root = git.get_toplevel(candidate_path)
      if root then
        local key = is_win and root:lower() or root
        if not seen[key] then
          seen[key] = true
          result[#result + 1] = {
            name = (type(candidate_name) == "string" and candidate_name ~= "")
              and candidate_name
              or vim.fs.basename(root),
            root = root,
          }
        end
      end
    end
  end

  return result
end

--- Get target git repositories.
--- Uses `workspace.get_repos()` when `workspace.nvim` is available;
--- falls back to the current working directory's git root.
---@return { name: string, root: string }[]
function M.get_repos()
  local ok, workspace = pcall(require, "workspace")
  if ok and type(workspace) == "table" and type(workspace.get_repos) == "function" then
    local call_ok, ws_repos = pcall(workspace.get_repos)
    if call_ok and type(ws_repos) == "table" and #ws_repos > 0 then
      local normalized = M.normalize_repos(ws_repos)
      if #normalized > 0 then
        return normalized
      end
    end
  end

  local root = git.get_toplevel()
  if not root then
    return {}
  end
  return {
    {
      name = vim.fs.basename(root),
      root = root,
    },
  }
end

return M
