local core_pr = require("pr_review.core.pr")
local core_diff = require("pr_review.core.diff")

local M = {}

local DEFAULT_GIT_CMD = "git"
local default_git_executable = vim.fn.executable(DEFAULT_GIT_CMD) == 1
local executable_cache = {
  [DEFAULT_GIT_CMD] = default_git_executable,
}

---@param git_cmd? string
---@return boolean
local function is_git_executable(git_cmd)
  local cmd = git_cmd or DEFAULT_GIT_CMD
  local cached = executable_cache[cmd]
  if cached ~= nil then
    return cached
  end
  local ok = vim.fn.executable(cmd) == 1
  executable_cache[cmd] = ok
  return ok
end

---@param text? string
---@return string
local function trim(text)
  if not text then
    return ""
  end
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

---Normalize a filesystem path into a canonical forward-slash form.
---Resolves realpath of the path or its nearest existing ancestor so Windows
---8.3 short paths and symlinks compare reliably.
---@param path string
---@return string
function M.normalize_path(path)
  if not path or path == "" then
    return ""
  end

  local abs = vim.fn.fnamemodify(path, ":p")
  local real = vim.uv.fs_realpath(abs)
  if real then
    return core_pr.clean_path(vim.fs.normalize(real))
  end

  local normalized = core_pr.clean_path(vim.fs.normalize(abs))
  local parts = {}
  local cur = normalized
  while cur and cur ~= "" do
    local parent = vim.fs.dirname(cur)
    if parent == cur then
      break
    end
    table.insert(parts, 1, vim.fs.basename(cur))
    local ancestor_real = vim.uv.fs_realpath(parent)
    if ancestor_real then
      local base = core_pr.clean_path(vim.fs.normalize(ancestor_real))
      return core_pr.clean_path(vim.fs.normalize(vim.fs.joinpath(base, unpack(parts))))
    end
    cur = parent
  end

  return normalized
end

---@param path string
---@return string
function M.path_key(path)
  return core_pr.path_key(M.normalize_path(path))
end

---@param file_path string
---@param dir_path string
---@return boolean
function M.path_in_dir(file_path, dir_path)
  if not file_path or file_path == "" or not dir_path or dir_path == "" then
    return false
  end
  return core_pr.path_in_dir(M.normalize_path(file_path), M.normalize_path(dir_path))
end

---@return string
function M.default_worktree_root()
  return M.normalize_path(vim.fs.joinpath(vim.fn.stdpath("cache"), "pr-review-worktrees"))
end

---@param repo_root string
---@param pr_id string|number
---@param opts? { worktree_root?: string }
---@return string
function M.worktree_path(repo_root, pr_id, opts)
  opts = opts or {}
  local base = (opts.worktree_root and opts.worktree_root ~= "") and M.normalize_path(opts.worktree_root)
    or M.default_worktree_root()
  return M.normalize_path(core_pr.worktree_path(M.normalize_path(repo_root), pr_id, base))
end

---@param repo_root? string
---@param args string[]
---@param opts? { git_cmd?: string, raw?: boolean }
---@return string|nil stdout
---@return string|nil err
function M.run(repo_root, args, opts)
  opts = opts or {}
  local git_cmd = opts.git_cmd or DEFAULT_GIT_CMD

  if not is_git_executable(git_cmd) then
    return nil, string.format("git CLI (%s) is not available in PATH", git_cmd)
  end

  local cmd = { git_cmd }
  if repo_root and repo_root ~= "" then
    table.insert(cmd, "-C")
    table.insert(cmd, repo_root)
  end
  for _, arg in ipairs(args) do
    table.insert(cmd, tostring(arg))
  end

  local ok, proc = pcall(vim.system, cmd, { text = not opts.raw })
  if not ok then
    return nil, string.format("failed to spawn %s: %s", git_cmd, tostring(proc))
  end

  local result = proc:wait()
  if result.code ~= 0 then
    local detail = trim(result.stderr)
    if detail == "" then
      detail = trim(result.stdout)
    end
    if detail == "" then
      detail = string.format("exit code %d", result.code)
    end
    return nil, string.format("git %s failed: %s", table.concat(args, " "), detail)
  end

  local stdout = result.stdout or ""
  if not opts.raw then
    stdout = trim(stdout)
  end
  return stdout, nil
end

---@param dir? string
---@param opts? { git_cmd?: string }
---@return string|nil root
---@return string|nil err
function M.git_root(dir, opts)
  local target = (dir and dir ~= "") and dir or vim.fn.getcwd()
  if not (opts and opts.git_cmd and opts.git_cmd ~= DEFAULT_GIT_CMD) then
    local root = vim.fs.root(target, ".git")
    if root and root ~= "" then
      return M.normalize_path(root), nil
    end
  end
  local out, err = M.run(target, { "rev-parse", "--show-toplevel" }, opts)
  if not out or out == "" then
    return nil, err or "not a git repository"
  end
  return M.normalize_path(out), nil
end

---@param repo_root string
---@param opts? { git_cmd?: string }
---@return table[]|nil worktrees
---@return string|nil err
function M.list_worktrees(repo_root, opts)
  local out, err = M.run(repo_root, { "worktree", "list", "--porcelain" }, {
    git_cmd = opts and opts.git_cmd,
    raw = true,
  })
  if not out then
    return nil, err
  end

  local worktrees = {}
  local current = nil
  for line in (out .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    if line == "" then
      if current then
        table.insert(worktrees, current)
        current = nil
      end
    else
      local wt_path = line:match("^worktree%s+(.+)$")
      if wt_path then
        if current then
          table.insert(worktrees, current)
        end
        current = {
          path = M.normalize_path(wt_path),
          detached = false,
          bare = false,
        }
      elseif current then
        local head = line:match("^HEAD%s+(.+)$")
        local branch = line:match("^branch%s+(.+)$")
        if head then
          current.head = head
        elseif branch then
          current.branch = branch
        elseif line == "detached" then
          current.detached = true
        elseif line == "bare" then
          current.bare = true
        end
      end
    end
  end
  if current then
    table.insert(worktrees, current)
  end

  return worktrees, nil
end

---@param repo_root string
---@param ref string
---@param opts? { git_cmd?: string }
---@return string|nil oid
local function verify_commit(repo_root, ref, opts)
  if not ref or ref == "" then
    return nil
  end
  local out = M.run(repo_root, { "rev-parse", "--verify", ref .. "^{commit}" }, opts)
  if out and out ~= "" then
    return out
  end
  return nil
end

---@param repo_root string
---@param remote string
---@param refspec string
---@param opts? { git_cmd?: string }
---@return string|nil oid
---@return string|nil err
local function fetch_commit(repo_root, remote, refspec, opts)
  local _, err = M.run(repo_root, { "fetch", "--no-tags", remote, refspec }, opts)
  if err then
    return nil, err
  end
  local oid, rev_err = M.run(repo_root, { "rev-parse", "--verify", "FETCH_HEAD^{commit}" }, opts)
  if not oid or oid == "" then
    return nil, rev_err or "failed to resolve FETCH_HEAD"
  end
  return oid, nil
end

---@param repo_root string
---@param target_oid string
---@param wt_path string
---@param opts? { git_cmd?: string }
---@return boolean reused
---@return string|nil err
local function ensure_detached_worktree(repo_root, target_oid, wt_path, opts)
  local worktrees = M.list_worktrees(repo_root, opts) or {}
  local target_key = M.path_key(wt_path)
  local registered = false

  for _, wt in ipairs(worktrees) do
    if M.path_key(wt.path) == target_key then
      registered = true
      break
    end
  end

  local stat = vim.uv.fs_stat(wt_path)
  if registered and stat and stat.type == "directory" then
    local _, checkout_err = M.run(wt_path, { "checkout", "--detach", "--force", target_oid }, opts)
    if checkout_err then
      return false, checkout_err
    end
    return true, nil
  end

  if registered and not stat then
    M.run(repo_root, { "worktree", "prune" }, opts)
  elseif not registered and stat then
    return false, string.format("worktree path already exists and is not a registered git worktree: %s", wt_path)
  end

  local parent_dir = vim.fs.dirname(wt_path)
  if parent_dir and parent_dir ~= "" then
    vim.fn.mkdir(parent_dir, "p")
  end

  local _, add_err = M.run(repo_root, { "worktree", "add", "--detach", wt_path, target_oid }, opts)
  if add_err then
    return false, add_err
  end

  return false, nil
end

---Expand a git ref (local ref, commit, or remote PR ref such as `pull/42/head`)
---into a detached worktree without touching the user's active branch.
---@param repo_root string
---@param ref string
---@param opts? { number?: string|number, id?: string|number, worktree_root?: string, worktree_path?: string, remote?: string, fetch_ref?: string, base_ref?: string, git_cmd?: string }
---@return table|nil result
---@return string|nil err
function M.expand_ref(repo_root, ref, opts)
  opts = opts or {}
  local root, root_err
  if opts.resolved_root and repo_root and repo_root ~= "" then
    root = M.normalize_path(repo_root)
  else
    root, root_err = M.git_root(repo_root, opts)
    if not root then
      return nil, root_err
    end
  end

  local remote = opts.remote or "origin"
  local target_oid = nil
  local last_err = nil

  if opts.fetch_ref and opts.fetch_ref ~= "" then
    target_oid, last_err = fetch_commit(root, remote, opts.fetch_ref, opts)
  end

  if not target_oid and ref and ref ~= "" then
    target_oid = verify_commit(root, ref, opts)
    if not target_oid then
      target_oid, last_err = fetch_commit(root, remote, ref, opts)
    end
  end

  if not target_oid then
    return nil, last_err or string.format("unable to resolve ref %q", tostring(ref))
  end

  local pr_id = opts.number or opts.id or ref
  local wt_path = opts.worktree_path and M.normalize_path(opts.worktree_path)
    or M.worktree_path(root, pr_id, opts)

  local reused, wt_err = ensure_detached_worktree(root, target_oid, wt_path, opts)
  if wt_err then
    return nil, wt_err
  end

  local base_oid = nil
  if opts.base_ref and opts.base_ref ~= "" then
    base_oid = verify_commit(root, opts.base_ref, opts)
      or verify_commit(root, remote .. "/" .. opts.base_ref, opts)
  end

  return {
    repo_root = root,
    repo_name = core_pr.repo_name(root),
    worktree_path = wt_path,
    head_oid = target_oid,
    base_oid = base_oid,
    reused = reused,
  }, nil
end

---Expand a PR into a detached git worktree.
---Fetches `pull/<number>/head` from remote by default, or uses `head_ref`/`commit`
---directly when provided (e.g. in local test mode).
---@param repo_root string
---@param pr_info table
---@param opts? { worktree_root?: string, worktree_path?: string, remote?: string, local_only?: boolean, git_cmd?: string }
---@return table|nil result
---@return string|nil err
function M.expand(repo_root, pr_info, opts)
  opts = opts or {}
  local pr, norm_err = core_pr.normalize_pr(pr_info)
  if not pr then
    return nil, norm_err
  end

  local root, root_err
  if opts.resolved_root and repo_root and repo_root ~= "" then
    root = M.normalize_path(repo_root)
  else
    root, root_err = M.git_root(repo_root, opts)
    if not root then
      return nil, root_err
    end
  end

  local remote = opts.remote or "origin"
  local number = pr.number
  local target_oid = nil
  local fetch_err = nil

  -- Support direct commit / head_ref for local test mode or pre-fetched refs.
  local direct_ref = pr.commit or pr.head_ref
  if direct_ref then
    target_oid = verify_commit(root, direct_ref, opts)
    if not target_oid and not opts.local_only then
      target_oid, fetch_err = fetch_commit(root, remote, direct_ref, opts)
    end
  end

  -- Standard GitHub PR fetch: pull/<number>/head.
  if not target_oid and number ~= nil and not opts.local_only then
    target_oid, fetch_err = fetch_commit(root, remote, "pull/" .. tostring(number) .. "/head", opts)
  end

  -- Fallback to headRefOid / headRefName.
  if not target_oid and pr.headRefOid then
    target_oid = verify_commit(root, pr.headRefOid, opts)
  end
  if not target_oid and pr.headRefName then
    target_oid = verify_commit(root, pr.headRefName, opts)
      or verify_commit(root, remote .. "/" .. pr.headRefName, opts)
    if not target_oid and not opts.local_only then
      target_oid, fetch_err = fetch_commit(root, remote, pr.headRefName, opts)
    end
  end

  if not target_oid then
    return nil, fetch_err or string.format("failed to resolve PR #%s head commit", tostring(number or "?"))
  end

  -- Resolve base commit for diffing via dense candidate list.
  local base_oid = nil
  for _, candidate in ipairs(core_pr.base_candidates(pr, remote)) do
    base_oid = verify_commit(root, candidate, opts)
    if base_oid then
      break
    end
  end
  if not base_oid and pr.baseRefName and not opts.local_only then
    base_oid = fetch_commit(root, remote, pr.baseRefName, opts)
  end

  local pr_id = core_pr.pr_id(pr, target_oid)
  local wt_path = opts.worktree_path and M.normalize_path(opts.worktree_path)
    or M.worktree_path(root, pr_id, opts)

  local reused, wt_err = ensure_detached_worktree(root, target_oid, wt_path, opts)
  if wt_err then
    return nil, wt_err
  end

  return {
    repo_root = root,
    repo_name = core_pr.repo_name(root),
    worktree_path = wt_path,
    head_oid = target_oid,
    base_oid = base_oid,
    reused = reused,
  }, nil
end

---Compute changed files between base_ref and head_ref.
---Returns entries `{ path, old_path, abs_path, status, added, removed, binary, base_ref, head_ref, repo_root, worktree_path }`.
---@param repo_root string
---@param base_ref string
---@param head_ref string
---@param opts? string|{ worktree_path?: string, git_cmd?: string }
---@return table[]|nil files
---@return string|nil err
function M.diff(repo_root, base_ref, head_ref, opts)
  local wt_dir = repo_root
  local git_opts = {}
  local resolved_root = false
  if type(opts) == "string" then
    wt_dir = opts
  elseif type(opts) == "table" then
    if opts.worktree_path and opts.worktree_path ~= "" then
      wt_dir = opts.worktree_path
    end
    git_opts.git_cmd = opts.git_cmd
    resolved_root = opts.resolved_root == true
  end

  local root, root_err
  if resolved_root and repo_root and repo_root ~= "" then
    root = M.normalize_path(repo_root)
  else
    root, root_err = M.git_root(repo_root, git_opts)
    if not root then
      return nil, root_err
    end
  end
  local norm_wt = M.normalize_path(wt_dir)

  -- Prefer merge-base so the diff reflects PR changes only.
  local diff_base = M.run(root, { "merge-base", base_ref, head_ref }, git_opts)
  if not diff_base or diff_base == "" then
    diff_base = base_ref
  end

  local status_raw, status_err = M.run(root, {
    "-c",
    "core.quotepath=false",
    "diff",
    "--name-status",
    "-z",
    diff_base,
    head_ref,
  }, { git_cmd = git_opts.git_cmd, raw = true })
  if not status_raw then
    return nil, status_err
  end

  local numstat_raw, numstat_err = M.run(root, {
    "-c",
    "core.quotepath=false",
    "diff",
    "--numstat",
    "-z",
    diff_base,
    head_ref,
  }, { git_cmd = git_opts.git_cmd, raw = true })
  if not numstat_raw then
    return nil, numstat_err
  end

  return core_diff.parse_changed_files(status_raw, numstat_raw, {
    repo_root = root,
    worktree_path = norm_wt,
    base_ref = diff_base,
    head_ref = head_ref,
    resolve_abs_path = function(wt, rel)
      return M.normalize_path(vim.fs.joinpath(wt, rel))
    end,
  }), nil
end

---Read file contents at a given git revision as a list of lines.
---@param repo_root string
---@param rev string
---@param file_path string
---@param opts? { git_cmd?: string }
---@return string[]|nil lines
---@return string|nil err
function M.show(repo_root, rev, file_path, opts)
  local git_path = file_path:gsub("\\", "/")
  local raw, err = M.run(repo_root, { "show", rev .. ":" .. git_path }, {
    git_cmd = opts and opts.git_cmd,
    raw = true,
  })
  if not raw then
    return nil, err
  end

  if raw == "" then
    return {}, nil
  end

  local lines = vim.split(raw, "\n", { plain = true })
  if #lines > 0 and lines[#lines] == "" then
    table.remove(lines, #lines)
  end
  for i, line in ipairs(lines) do
    if line:sub(-1) == "\r" then
      lines[i] = line:sub(1, -2)
    end
  end
  return lines, nil
end

---Resolve the main git repository directory for a worktree path so removal
---never runs with cwd inside the worktree itself (important on Windows).
---@param worktree_path string
---@param opts? { repo_root?: string, git_cmd?: string }
---@return string|nil
local function resolve_main_repo(worktree_path, opts)
  if opts and opts.repo_root and opts.repo_root ~= "" then
    return M.normalize_path(opts.repo_root)
  end

  local common_dir = M.run(worktree_path, { "rev-parse", "--git-common-dir" }, opts)
  if not common_dir or common_dir == "" then
    return nil
  end

  local abs_common = common_dir
  if not common_dir:match("^/") and not common_dir:match("^%a:[/\\]") then
    abs_common = vim.fs.joinpath(worktree_path, common_dir)
  end
  abs_common = M.normalize_path(abs_common)

  if vim.fs.basename(abs_common) == ".git" then
    return M.normalize_path(vim.fs.dirname(abs_common))
  end
  return abs_common
end

---Remove a git worktree via `git worktree remove --force`.
---@param worktree_path string
---@param opts? { repo_root?: string, git_cmd?: string }
---@return boolean ok
---@return string|nil err
function M.cleanup(worktree_path, opts)
  if not worktree_path or worktree_path == "" then
    return false, "worktree_path is required"
  end

  local norm_wt = M.normalize_path(worktree_path)
  local main_repo = resolve_main_repo(norm_wt, opts)
  if not main_repo then
    if not vim.uv.fs_stat(norm_wt) then
      return true, nil
    end
    return false, string.format("unable to determine parent git repository for worktree: %s", norm_wt)
  end

  local _, err = M.run(main_repo, { "worktree", "remove", "--force", norm_wt }, opts)
  if err then
    if not vim.uv.fs_stat(norm_wt) then
      M.run(main_repo, { "worktree", "prune" }, opts)
      return true, nil
    end
    return false, err
  end

  return true, nil
end

return M
