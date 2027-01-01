local core_pr = require("pr_review.core.pr")
local git = require("pr_review.integrations.git")

local M = {}

---Resolve repositories from `workspace.nvim` when available, otherwise fallback
---to the current working directory's git root.
---@param opts? { git_cmd?: string, cwd?: string }
---@return { name: string, path: string }[]
function M.get_repos(opts)
  opts = opts or {}
  local repos = {}
  local seen = {}

  local function add_repo(raw_path, explicit_name)
    if type(raw_path) ~= "string" or raw_path == "" then
      return
    end
    local root = git.git_root(raw_path, { git_cmd = opts.git_cmd })
    if not root then
      return
    end
    local key = git.path_key(root)
    if seen[key] then
      return
    end
    seen[key] = true
    table.insert(repos, {
      name = (type(explicit_name) == "string" and explicit_name ~= "") and explicit_name or core_pr.repo_name(root),
      path = root,
    })
  end

  local ok, workspace = pcall(require, "workspace")
  if ok and type(workspace) == "table" and type(workspace.get_repos) == "function" then
    local call_ok, ws_repos = pcall(workspace.get_repos)
    if call_ok and type(ws_repos) == "table" then
      for _, entry in ipairs(ws_repos) do
        if type(entry) == "string" then
          add_repo(entry, nil)
        elseif type(entry) == "table" then
          add_repo(entry.path or entry.root or entry.dir, entry.name)
        end
      end
    end
  end

  if #repos == 0 then
    add_repo(opts.cwd or vim.fn.getcwd(), nil)
  end

  return repos
end

---Resolve a repository root from an explicit path, current buffer, cwd, or workspace repos.
---@param explicit_root? string
---@param opts? { git_cmd?: string }
---@return string|nil root
---@return string|nil err
function M.resolve_repo_root(explicit_root, opts)
  opts = opts or {}
  local git_opts = { git_cmd = opts.git_cmd }

  if explicit_root and explicit_root ~= "" then
    return git.git_root(explicit_root, git_opts)
  end

  local buf_name = vim.api.nvim_buf_get_name(0)
  if buf_name ~= "" then
    local buf_dir = vim.fs.dirname(buf_name)
    local buf_root = git.git_root(buf_dir, git_opts)
    if buf_root then
      return buf_root, nil
    end
  end

  local cwd_root, err = git.git_root(vim.fn.getcwd(), git_opts)
  if cwd_root then
    return cwd_root, nil
  end

  local repos = M.get_repos(git_opts)
  if #repos > 0 then
    return repos[1].path, nil
  end

  return nil, err or "could not determine git repository root"
end

return M
