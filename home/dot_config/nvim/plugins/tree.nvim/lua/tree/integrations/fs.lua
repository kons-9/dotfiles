-- Filesystem integration for tree.nvim.
-- Uses os-wrapper.nvim when available and falls back to vim.uv so tests can
-- run in isolation without external runtimepath dependencies.

local path_mod = require("tree.core.path")

local M = {}

local uv = vim.uv or vim.loop
local DEFAULT_IS_WINDOWS = path_mod.DEFAULT_IS_WINDOWS

local ow_checked = false
local ow_cache = nil

---@return table|nil
local function get_os_wrapper()
  if ow_checked then
    return ow_cache
  end
  ow_checked = true
  local loaded = package.loaded["os_wrapper"]
  if loaded ~= nil then
    ow_cache = type(loaded) == "table" and loaded or nil
    return ow_cache
  end
  local ok, mod = pcall(require, "os_wrapper")
  if ok and type(mod) == "table" then
    ow_cache = mod
    return ow_cache
  end
  ow_cache = nil
  return nil
end

---@return boolean
function M.is_windows()
  local ow = get_os_wrapper()
  if ow and ow.env and type(ow.env.is_windows) == "function" then
    return ow.env.is_windows()
  end
  return DEFAULT_IS_WINDOWS
end

---@param path string
---@return string
function M.normalize_path(path)
  local ow = get_os_wrapper()
  if ow and ow.path and type(ow.path.normalize) == "function" then
    return ow.path.normalize(path)
  end
  return path_mod.normalize_path(path)
end

---@param path string
---@return string
function M.path_key(path)
  local ow = get_os_wrapper()
  if ow and ow.path and type(ow.path.key) == "function" then
    return ow.path.key(path)
  end
  return path_mod.path_key(path, M.is_windows())
end

---@param ... string
---@return string
function M.join_path(...)
  local ow = get_os_wrapper()
  if ow and ow.path and type(ow.path.join) == "function" then
    return ow.path.join(...)
  end
  return path_mod.join_path(...)
end

---@param path string
---@return string
function M.dirname(path)
  local ow = get_os_wrapper()
  if ow and ow.path and type(ow.path.dirname) == "function" then
    return ow.path.dirname(path)
  end
  return path_mod.dirname(path)
end

---@param path string
---@return string
function M.basename(path)
  local ow = get_os_wrapper()
  if ow and ow.path and type(ow.path.basename) == "function" then
    return ow.path.basename(path)
  end
  return path_mod.basename(path)
end

---@param path string
---@return table|nil
function M.stat(path)
  local ow = get_os_wrapper()
  if ow and ow.fs and type(ow.fs.stat) == "function" then
    return ow.fs.stat(path)
  end
  if type(path) ~= "string" or path == "" then
    return nil
  end
  return uv.fs_stat(path)
end

---@param path string
---@return boolean
function M.exists(path)
  return M.stat(path) ~= nil
end

---@param path string
---@return boolean
function M.is_dir(path)
  local st = M.stat(path)
  return st ~= nil and st.type == "directory"
end

---@param path string
---@return boolean
function M.is_file(path)
  local st = M.stat(path)
  return st ~= nil and st.type == "file"
end

---@param dir string
---@return boolean, string|nil
function M.mkdir_p(dir)
  local ow = get_os_wrapper()
  if ow and ow.fs and type(ow.fs.mkdir_p) == "function" then
    return ow.fs.mkdir_p(dir)
  end
  if type(dir) ~= "string" or dir == "" then
    return false, "empty directory path"
  end
  local ok = vim.fn.mkdir(dir, "p")
  if ok == 0 and not M.is_dir(dir) then
    return false, "failed to create directory: " .. dir
  end
  return true, nil
end

---@param path string
---@return boolean, string|nil
local function unlink_file(path)
  local ow = get_os_wrapper()
  if ow and ow.fs and type(ow.fs.unlink) == "function" then
    return ow.fs.unlink(path)
  end
  local ok, err = uv.fs_unlink(path)
  if not ok then
    return false, tostring(err)
  end
  return true, nil
end

---@param src string
---@param dst string
---@return boolean, string|nil
local function copy_single_file(src, dst)
  local ow = get_os_wrapper()
  if ow and ow.fs and type(ow.fs.copy_file) == "function" then
    return ow.fs.copy_file(src, dst)
  end
  local parent = M.dirname(dst)
  if parent ~= "" and parent ~= "." then
    local mok, merr = M.mkdir_p(parent)
    if not mok then
      return false, merr
    end
  end
  local ok, err = uv.fs_copyfile(src, dst)
  if not ok then
    return false, tostring(err)
  end
  return true, nil
end

-- Cache whether git is executable so we don't probe PATH on every directory.
local git_available = nil
local function has_git()
  if git_available == nil then
    git_available = vim.fn.executable("git") == 1
  end
  return git_available
end

-- Cache enclosing git repository roots across renders so parent directories
-- are not walked repeatedly. Cleared on explicit refresh.
local git_root_cache = {}

function M.clear_git_root_cache()
  git_root_cache = {}
end

---Find the enclosing Git repository root for `dir` (nil if outside a repo).
---@param dir string
---@return string|nil
local function find_git_root(dir)
  local dkey = M.path_key(M.normalize_path(dir))
  local cached = git_root_cache[dkey]
  if cached ~= nil then
    return cached or nil
  end
  local root = vim.fs.root(dir, ".git")
  local norm = root and M.normalize_path(root) or false
  git_root_cache[dkey] = norm
  return norm or nil
end

local function group_paths_by_repo(paths)
  local by_repo = {}
  local repo_order = {}
  for i = 1, #paths do
    local p = M.normalize_path(paths[i])
    local dir = M.dirname(p)
    local repo = find_git_root(dir)
    if repo then
      local rkey = M.path_key(repo)
      local bucket = by_repo[rkey]
      if not bucket then
        bucket = { root = repo, rels = {}, rel_to_key = {} }
        by_repo[rkey] = bucket
        repo_order[#repo_order + 1] = rkey
      end
      local prefix = repo:sub(-1) == "/" and repo or (repo .. "/")
      if M.path_key(p:sub(1, #prefix)) == M.path_key(prefix) then
        local rel = p:sub(#prefix + 1)
        if rel ~= "" then
          bucket.rels[#bucket.rels + 1] = rel
          bucket.rel_to_key[rel] = M.path_key(p)
        end
      end
    end
  end
  return by_repo, repo_order
end

local function collect_ignored_from_result(bucket, result, ignored_keys)
  if result and result.code == 0 and result.stdout then
    for rel in result.stdout:gmatch("[^%z]+") do
      local norm_rel = rel:gsub("\\", "/"):gsub("/+$", "")
      local key = bucket.rel_to_key[norm_rel] or M.path_key(M.join_path(bucket.root, norm_rel))
      ignored_keys[key] = true
    end
  end
end

---Batch-check which paths across a repository are Git-ignored using a single
---`git check-ignore -z --stdin` invocation per repo root instead of once per
---expanded directory (spawning git per directory costs ~300ms each on Windows).
---@param paths string[]
---@return table<string, boolean> ignored_keys
function M.check_git_ignored_batch(paths)
  local ignored_keys = {}
  if not paths or #paths == 0 or not has_git() then
    return ignored_keys
  end

  local by_repo, repo_order = group_paths_by_repo(paths)
  for _, rkey in ipairs(repo_order) do
    local bucket = by_repo[rkey]
    if #bucket.rels > 0 then
      local ok, result = pcall(function()
        return vim.system({ "git", "check-ignore", "-z", "--stdin" }, {
          cwd = bucket.root,
          stdin = table.concat(bucket.rels, "\0") .. "\0",
        }):wait()
      end)
      if ok then
        collect_ignored_from_result(bucket, result, ignored_keys)
      end
    end
  end

  return ignored_keys
end

---Async variant of `check_git_ignored_batch` using `vim.system` without `:wait()`.
---Invokes `callback(ignored_keys)` on the main loop once all repo queries finish.
---@param paths string[]
---@param callback fun(ignored_keys: table<string, boolean>)
function M.check_git_ignored_batch_async(paths, callback)
  local ignored_keys = {}
  if not paths or #paths == 0 or not has_git() then
    vim.schedule(function()
      callback(ignored_keys)
    end)
    return
  end

  local by_repo, repo_order = group_paths_by_repo(paths)
  local pending_buckets = {}
  for _, rkey in ipairs(repo_order) do
    local bucket = by_repo[rkey]
    if #bucket.rels > 0 then
      pending_buckets[#pending_buckets + 1] = bucket
    end
  end

  local remaining = #pending_buckets
  if remaining == 0 then
    vim.schedule(function()
      callback(ignored_keys)
    end)
    return
  end

  for _, bucket in ipairs(pending_buckets) do
    local ok = pcall(vim.system, { "git", "check-ignore", "-z", "--stdin" }, {
      cwd = bucket.root,
      stdin = table.concat(bucket.rels, "\0") .. "\0",
    }, vim.schedule_wrap(function(result)
      collect_ignored_from_result(bucket, result, ignored_keys)
      remaining = remaining - 1
      if remaining == 0 then
        callback(ignored_keys)
      end
    end))
    if not ok then
      remaining = remaining - 1
      if remaining == 0 then
        vim.schedule(function()
          callback(ignored_keys)
        end)
      end
    end
  end
end

-- Let Git handle inherited rules, negations, and tracked files. Use one
-- NUL-delimited query per directory, including empty directories as candidates.
local function filter_git_ignored(dir, entries)
  if #entries == 0 or not has_git() then
    return entries
  end
  if not find_git_root(dir) then
    return entries
  end

  local paths = {}
  for i, entry in ipairs(entries) do
    paths[i] = "./" .. entry.name
  end
  local ok, result = pcall(function()
    return vim.system({ "git", "check-ignore", "-z", "--stdin" }, {
      cwd = dir,
      stdin = table.concat(paths, "\0") .. "\0",
    }):wait()
  end)
  if not ok or result.code ~= 0 then
    return entries -- No matches, no repository, or Git is unavailable.
  end

  local ignored = {}
  for path in result.stdout:gmatch("[^%z]+") do
    ignored[path] = true
  end
  return vim.tbl_filter(function(entry)
    return not ignored["./" .. entry.name]
  end, entries)
end

---@param dir string
---@param opts? { show_hidden?: boolean, skip_git_ignore?: boolean }
---@return { name: string, path: string, is_dir: boolean }[], string|nil
function M.list_dir(dir, opts)
  opts = opts or {}
  local show_hidden = not not opts.show_hidden
  local skip_git_ignore = not not opts.skip_git_ignore
  local norm_dir = M.normalize_path(dir)

  local handle, err = uv.fs_scandir(norm_dir)
  if not handle then
    return {}, err and tostring(err) or ("cannot read directory: " .. norm_dir)
  end

  local prefix = norm_dir:sub(-1) == "/" and norm_dir or (norm_dir .. "/")
  local entries = {}
  while true do
    local name, ftype = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if show_hidden or name:sub(1, 1) ~= "." then
      local full = prefix .. name
      local is_dir = ftype == "directory"
      if ftype == "link" or ftype == nil then
        local st = M.stat(full)
        is_dir = st ~= nil and st.type == "directory"
      end
      entries[#entries + 1] = {
        name = name,
        path = full,
        is_dir = is_dir,
      }
    end
  end

  if not show_hidden and not skip_git_ignore then
    entries = filter_git_ignored(norm_dir, entries)
  end

  local lower_names = {}
  for i = 1, #entries do
    local e = entries[i]
    lower_names[e] = e.name:lower()
  end

  table.sort(entries, function(a, b)
    if a.is_dir ~= b.is_dir then
      return a.is_dir
    end
    local la, lb = lower_names[a], lower_names[b]
    if la ~= lb then
      return la < lb
    end
    return a.name < b.name
  end)

  return entries, nil
end

---@param target string
---@param is_dir boolean
---@return boolean, string|nil
function M.create(target, is_dir)
  local norm = M.normalize_path(target)
  if is_dir then
    return M.mkdir_p(norm)
  end
  local parent = M.dirname(norm)
  if parent ~= "" and parent ~= "." then
    local mok, merr = M.mkdir_p(parent)
    if not mok then
      return false, merr
    end
  end
  local ow = get_os_wrapper()
  if ow and ow.fs and type(ow.fs.write_file) == "function" then
    return ow.fs.write_file(norm, "")
  end
  local f, err = io.open(norm, "wb")
  if not f then
    return false, tostring(err)
  end
  f:close()
  return true, nil
end

---@param src string
---@param dst string
---@param is_dir boolean
---@return boolean, string|nil
function M.copy(src, dst, is_dir)
  local nsrc = M.normalize_path(src)
  local ndst = M.normalize_path(dst)
  local st = M.stat(nsrc)
  if not st then
    return false, "copy source does not exist: " .. nsrc
  end
  local actually_dir = is_dir or st.type == "directory"
  if not actually_dir then
    return copy_single_file(nsrc, ndst)
  end

  local mok, merr = M.mkdir_p(ndst)
  if not mok then
    return false, merr
  end

  local handle, serr = uv.fs_scandir(nsrc)
  if not handle then
    return false, tostring(serr)
  end
  while true do
    local name, ftype = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local child_src = M.join_path(nsrc, name)
    local child_dst = M.join_path(ndst, name)
    local child_is_dir = ftype == "directory"
    if ftype == nil then
      local cst = M.stat(child_src)
      child_is_dir = cst ~= nil and cst.type == "directory"
    end
    local cok, cerr = M.copy(child_src, child_dst, child_is_dir)
    if not cok then
      return false, cerr
    end
  end
  return true, nil
end

---@param target string
---@param is_dir? boolean
---@return boolean, string|nil
function M.delete(target, is_dir)
  local norm = M.normalize_path(target)
  local lst = uv.fs_lstat(norm)
  if not lst then
    return true, nil
  end
  -- Never recurse into symlinks; unlink them directly.
  if lst.type ~= "directory" then
    return unlink_file(norm)
  end

  local handle, serr = uv.fs_scandir(norm)
  if not handle then
    return false, tostring(serr)
  end
  while true do
    local name, ftype = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local child = M.join_path(norm, name)
    local child_is_dir = ftype == "directory"
    local dok, derr = M.delete(child, child_is_dir)
    if not dok then
      return false, derr
    end
  end

  local rok, rerr = uv.fs_rmdir(norm)
  if not rok then
    return false, tostring(rerr)
  end
  return true, nil
end

---@param src string
---@param dst string
---@param is_dir boolean
local function update_open_buffers(src, dst, is_dir)
  local nsrc = M.normalize_path(src)
  local ndst = M.normalize_path(dst)
  local src_key = M.path_key(nsrc)
  local src_prefix_key = src_key:sub(-1) == "/" and src_key or (src_key .. "/")

  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf) then
      local bt = vim.bo[buf].buftype
      if bt == "" then
        local bname = vim.api.nvim_buf_get_name(buf)
        if bname ~= "" then
          local nb = M.normalize_path(bname)
          local bk = M.path_key(nb)
          if bk == src_key then
            pcall(vim.api.nvim_buf_set_name, buf, ndst)
          elseif is_dir and bk:sub(1, #src_prefix_key) == src_prefix_key then
            local suffix = nb:sub(#src_prefix_key + 1)
            local new_name = M.join_path(ndst, suffix)
            pcall(vim.api.nvim_buf_set_name, buf, new_name)
          end
        end
      end
    end
  end
end

---@param src string
---@param dst string
---@param is_dir boolean
---@return boolean, string|nil
function M.move(src, dst, is_dir)
  local nsrc = M.normalize_path(src)
  local ndst = M.normalize_path(dst)
  local parent = M.dirname(ndst)
  if parent ~= "" and parent ~= "." then
    local mok, merr = M.mkdir_p(parent)
    if not mok then
      return false, merr
    end
  end

  local ok, err = uv.fs_rename(nsrc, ndst)
  if not ok then
    -- Fallback for cross-device moves (EXDEV).
    local err_str = tostring(err)
    if err_str:find("EXDEV", 1, true) then
      local cok, cerr = M.copy(nsrc, ndst, is_dir)
      if not cok then
        return false, cerr
      end
      local dok, derr = M.delete(nsrc, is_dir)
      if not dok then
        return false, derr
      end
    else
      return false, err_str
    end
  end

  update_open_buffers(nsrc, ndst, is_dir)
  return true, nil
end

---@param ops { op: string, target?: string, src?: string, dst?: string, is_dir: boolean }[]
---@return boolean, string|nil, integer
function M.execute_plan(ops)
  ops = ops or {}
  for i = 1, #ops do
    local op = ops[i]
    local ok, err
    if op.op == "create" then
      ok, err = M.create(op.target, op.is_dir)
    elseif op.op == "move" then
      ok, err = M.move(op.src, op.dst, op.is_dir)
    elseif op.op == "copy" then
      ok, err = M.copy(op.src, op.dst, op.is_dir)
    elseif op.op == "delete" then
      ok, err = M.delete(op.target, op.is_dir)
    else
      return false, "unknown operation: " .. tostring(op.op), i - 1
    end
    if not ok then
      return false, err, i - 1
    end
  end
  return true, nil, #ops
end

return M
