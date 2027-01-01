-- Filesystem integration for tree.nvim.
-- Uses os-wrapper.nvim when available and falls back to vim.uv so tests can
-- run in isolation without external runtimepath dependencies.

local path_mod = require("tree.core.path")

local M = {}

local uv = vim.uv or vim.loop
local DEFAULT_IS_WINDOWS = path_mod.DEFAULT_IS_WINDOWS

---@return table|nil
local function get_os_wrapper()
  local loaded = package.loaded["os_wrapper"]
  if loaded ~= nil then
    return type(loaded) == "table" and loaded or nil
  end
  local ok, mod = pcall(require, "os_wrapper")
  if ok and type(mod) == "table" then
    return mod
  end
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

-- Let Git handle inherited rules, negations, and tracked files. Use one
-- NUL-delimited query per directory, including empty directories as candidates.
local function filter_git_ignored(dir, entries)
  if #entries == 0 or vim.fn.executable("git") ~= 1 then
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
---@param opts? { show_hidden?: boolean }
---@return { name: string, path: string, is_dir: boolean }[], string|nil
function M.list_dir(dir, opts)
  opts = opts or {}
  local show_hidden = not not opts.show_hidden
  local norm_dir = M.normalize_path(dir)

  local handle, err = uv.fs_scandir(norm_dir)
  if not handle then
    return {}, err and tostring(err) or ("cannot read directory: " .. norm_dir)
  end

  local entries = {}
  while true do
    local name, ftype = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if show_hidden or name:sub(1, 1) ~= "." then
      local full = M.join_path(norm_dir, name)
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

  if not show_hidden then
    entries = filter_git_ignored(norm_dir, entries)
  end

  table.sort(entries, function(a, b)
    if a.is_dir ~= b.is_dir then
      return a.is_dir
    end
    local la, lb = a.name:lower(), b.name:lower()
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
