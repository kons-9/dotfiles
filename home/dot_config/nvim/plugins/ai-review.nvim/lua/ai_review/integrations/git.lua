-- Git CLI adapter using temporary GIT_INDEX_FILE so the real index is never mutated.

local core_changes = require("ai_review.core.changes")
local core_snapshot = require("ai_review.core.snapshot")

local M = {}

M.EMPTY_TREE_OID = core_snapshot.EMPTY_TREE_OID
M.normalize_path = core_changes.normalize_path

local git_executable = vim.fn.executable("git") == 1

--- Return whether `git` CLI is available in PATH (cached at module load).
---@return boolean
function M.is_available()
  return git_executable
end

M.AUTHOR_ENV = {
  GIT_AUTHOR_NAME = "ai-review",
  GIT_AUTHOR_EMAIL = "ai-review@local",
  GIT_COMMITTER_NAME = "ai-review",
  GIT_COMMITTER_EMAIL = "ai-review@local",
}

--- Trim trailing CR/LF whitespace from single-line git output.
---@param s string
---@return string
function M.trim(s)
  return (s:gsub("[\r\n]+$", ""))
end

--- Run a git command synchronously using vim.system (Windows-safe).
---@param repo_root string
---@param args string[]
---@param opts? { env?: table<string, string>, text?: boolean, stdin?: string }
---@return { ok: boolean, code: integer, stdout: string, stderr: string }
function M.run(repo_root, args, opts)
  opts = opts or {}
  if not git_executable then
    return {
      ok = false,
      code = -1,
      stdout = "",
      stderr = "git CLI is not available in PATH",
    }
  end
  local cmd = { "git" }
  for i = 1, #args do
    cmd[#cmd + 1] = args[i]
  end

  local sys_opts = {
    cwd = repo_root,
    text = opts.text == true,
    env = opts.env,
    stdin = opts.stdin,
  }

  local result = vim.system(cmd, sys_opts):wait()
  return {
    ok = result.code == 0,
    code = result.code or -1,
    stdout = result.stdout or "",
    stderr = result.stderr or "",
  }
end

--- Resolve the git root directory for a given directory.
---@param dir? string
---@return string?
function M.get_toplevel(dir)
  local target = dir or vim.uv.cwd()
  if not target then
    return nil
  end
  local root = vim.fs.root(target, ".git")
  if root then
    return M.normalize_path(root)
  end
  local res = M.run(target, { "rev-parse", "--show-toplevel" }, { text = true })
  if res.ok then
    local top = M.trim(res.stdout)
    if top ~= "" then
      return M.normalize_path(top)
    end
  end
  return nil
end

--- Resolve the absolute git directory (<git-dir>) for a repository.
---@param repo_root string
---@return string?
function M.get_git_dir(repo_root)
  if type(repo_root) == "string" and repo_root ~= "" then
    local norm_root = M.normalize_path(repo_root)
    local dot_git = norm_root .. "/.git"
    local stat = vim.uv.fs_stat(dot_git)
    if stat then
      if stat.type == "directory" then
        return dot_git
      elseif stat.type == "file" then
        local fd = vim.uv.fs_open(dot_git, "r", 438)
        if fd then
          local content = vim.uv.fs_read(fd, stat.size, 0)
          vim.uv.fs_close(fd)
          if type(content) == "string" then
            local gitdir = content:match("^gitdir:%s*([^\r\n]+)")
            if gitdir then
              gitdir = M.normalize_path((gitdir:gsub("%s+$", "")))
              if gitdir ~= "" then
                if gitdir:match("^/") or gitdir:match("^%a:/") then
                  return gitdir
                end
                return M.normalize_path(vim.fs.normalize(norm_root .. "/" .. gitdir))
              end
            end
          end
        end
      end
    end
  end

  local res = M.run(repo_root, { "rev-parse", "--absolute-git-dir" }, { text = true })
  if res.ok then
    local gd = M.trim(res.stdout)
    if gd ~= "" then
      return M.normalize_path(gd)
    end
  end

  local fallback = M.run(repo_root, { "rev-parse", "--git-dir" }, { text = true })
  if not fallback.ok then
    return nil
  end
  local rel = M.trim(fallback.stdout)
  if rel == "" then
    return nil
  end
  rel = M.normalize_path(rel)
  if rel:match("^/") or rel:match("^%a:/") then
    return rel
  end
  return M.normalize_path(repo_root .. "/" .. rel)
end

--- Resolve a git revision to its object ID, or nil if it does not exist.
---@param repo_root string
---@param ref string
---@return string?
function M.rev_parse(repo_root, ref)
  local res = M.run(repo_root, { "rev-parse", "--verify", "--quiet", ref }, { text = true })
  if not res.ok then
    return nil
  end
  local oid = M.trim(res.stdout)
  return oid ~= "" and oid or nil
end

--- Check whether a git ref/revision exists.
---@param repo_root string
---@param ref string
---@return boolean
function M.ref_exists(repo_root, ref)
  return M.rev_parse(repo_root, ref) ~= nil
end

--- Read the target of a symbolic ref if it is symbolic, else nil.
---@param repo_root string
---@param ref string
---@return string?
function M.symbolic_ref_read(repo_root, ref)
  local res = M.run(repo_root, { "symbolic-ref", "--quiet", ref }, { text = true })
  if not res.ok then
    return nil
  end
  local target = M.trim(res.stdout)
  return target ~= "" and target or nil
end

--- Point a symbolic ref to a target ref.
---@param repo_root string
---@param ref string
---@param target_ref string
---@return boolean, string?
function M.symbolic_ref_set(repo_root, ref, target_ref)
  local res = M.run(repo_root, { "symbolic-ref", ref, target_ref }, { text = true })
  if not res.ok then
    return false, M.trim(res.stderr)
  end
  return true, nil
end

--- Update a git ref to point to an object ID.
---@param repo_root string
---@param ref string
---@param oid string
---@return boolean, string?
function M.update_ref(repo_root, ref, oid)
  local res = M.run(repo_root, { "update-ref", ref, oid }, { text = true })
  if not res.ok then
    return false, M.trim(res.stderr)
  end
  return true, nil
end

--- Create a detached commit object from a tree OID using ai-review author metadata.
---@param repo_root string
---@param tree_oid string
---@param message string
---@return string?, string?
function M.commit_tree(repo_root, tree_oid, message)
  local res = M.run(
    repo_root,
    { "commit-tree", tree_oid, "-m", message },
    { env = M.AUTHOR_ENV, text = true }
  )
  if not res.ok then
    return nil, "git commit-tree failed: " .. M.trim(res.stderr)
  end
  local oid = M.trim(res.stdout)
  if oid == "" then
    return nil, "git commit-tree returned empty OID"
  end
  return oid, nil
end

--- List refs under a prefix using tab-delimited metadata fields.
---@param repo_root string
---@param ref_prefix string
---@return string
function M.for_each_ref(repo_root, ref_prefix)
  local res = M.run(repo_root, {
    "for-each-ref",
    "--sort=-creatordate",
    "--format=%(refname)\t%(objectname)\t%(creatordate:iso-strict)\t%(subject)",
    ref_prefix,
  }, { text = true })
  if not res.ok then
    return ""
  end
  return res.stdout
end

--- Run `git diff-tree --name-status -z --no-renames` between two trees/commits.
---@param repo_root string
---@param base_oid string
---@param target_oid string
---@return { ok: boolean, code: integer, stdout: string, stderr: string }
function M.diff_tree_name_status(repo_root, base_oid, target_oid)
  return M.run(repo_root, {
    "-c",
    "core.quotepath=false",
    "diff-tree",
    "-r",
    "--no-renames",
    "--name-status",
    "-z",
    base_oid,
    target_oid,
  }, { text = false })
end

--- Run `git diff-tree --numstat -z --no-renames` between two trees/commits.
---@param repo_root string
---@param base_oid string
---@param target_oid string
---@return { ok: boolean, code: integer, stdout: string, stderr: string }
function M.diff_tree_numstat(repo_root, base_oid, target_oid)
  return M.run(repo_root, {
    "-c",
    "core.quotepath=false",
    "diff-tree",
    "-r",
    "--no-renames",
    "--numstat",
    "-z",
    base_oid,
    target_oid,
  }, { text = false })
end

--- Read exact raw bytes of a file at a git revision (binary-safe).
---@param repo_root string
---@param ref string
---@param rel_path string
---@return string?, string?
function M.show_bytes(repo_root, ref, rel_path)
  local spec = string.format("%s:%s", ref, rel_path)
  local res = M.run(repo_root, { "show", spec }, { text = false })
  if not res.ok then
    return nil, M.trim(res.stderr)
  end
  return res.stdout, nil
end

--- Read exact raw bytes of a file at a git revision asynchronously (binary-safe).
---@param repo_root string
---@param ref string
---@param rel_path string
---@param cb fun(bytes?: string, err?: string)
function M.show_bytes_async(repo_root, ref, rel_path, cb)
  if not git_executable then
    vim.schedule(function()
      cb(nil, "git CLI is not available in PATH")
    end)
    return
  end
  local spec = string.format("%s:%s", ref, rel_path)
  local ok, proc = pcall(
    vim.system,
    { "git", "show", spec },
    { cwd = repo_root, text = false },
    vim.schedule_wrap(function(result)
      if result and result.code == 0 then
        cb(result.stdout or "", nil)
      else
        cb(nil, M.trim((result and result.stderr) or "git show failed"))
      end
    end)
  )
  if not ok then
    vim.schedule(function()
      cb(nil, tostring(proc))
    end)
  end
end

--- Copy a file using libuv if it exists.
---@param src string
---@param dst string
---@return boolean
local function copy_file_if_exists(src, dst)
  local stat = vim.uv.fs_stat(src)
  if not stat or stat.type ~= "file" then
    pcall(vim.uv.fs_unlink, dst)
    return false
  end
  local ok = vim.uv.fs_copyfile(src, dst)
  return ok ~= nil
end

local last_index_hr = 0

--- Generate a unique temporary index filename with PID and monotonic hrtime suffix.
---@param prefix? string
---@return string
function M.make_temp_index_name(prefix)
  local pid = vim.fn.getpid()
  local hr = vim.uv.hrtime() or 0
  if hr <= last_index_hr then
    hr = last_index_hr + 1
  end
  last_index_hr = hr
  return string.format("%s-%d-%.0f", prefix or "ai-review-index", pid, hr)
end

--- Build a git tree OID representing the entire current worktree (tracked + untracked)
--- without mutating the user's real git index.
---@param repo_root string
---@param index_prefix? string
---@return string?, string?
function M.build_worktree_tree(repo_root, index_prefix)
  local git_dir = M.get_git_dir(repo_root)
  if not git_dir then
    return nil, "not a git repository: " .. repo_root
  end

  local real_index = git_dir .. "/index"
  local temp_index = git_dir .. "/" .. M.make_temp_index_name(index_prefix)

  local function cleanup_temp_index()
    pcall(vim.uv.fs_unlink, temp_index)
    pcall(vim.uv.fs_unlink, temp_index .. ".lock")
  end

  local ok, tree_oid, err = pcall(function()
    copy_file_if_exists(real_index, temp_index)

    local env = { GIT_INDEX_FILE = temp_index }
    local add_res = M.run(repo_root, { "add", "--all", "--ignore-errors", "." }, { env = env, text = true })
    if not add_res.ok then
      return nil, "git add failed: " .. M.trim(add_res.stderr)
    end

    local write_res = M.run(repo_root, { "write-tree" }, { env = env, text = true })
    if not write_res.ok then
      return nil, "git write-tree failed: " .. M.trim(write_res.stderr)
    end

    local oid = M.trim(write_res.stdout)
    if oid == "" then
      return nil, "git write-tree returned empty OID"
    end

    return oid, nil
  end)

  cleanup_temp_index()

  if not ok then
    return nil, tostring(tree_oid)
  end

  return tree_oid, err
end

return M
