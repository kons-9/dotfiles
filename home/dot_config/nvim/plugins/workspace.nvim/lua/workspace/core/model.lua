---@class WorkspaceFolder
---@field name string
---@field path string
---@field git_root string|nil

---@class WorkspaceState
---@field file string|nil
---@field name string|nil
---@field folders WorkspaceFolder[]

---@class WorkspaceWarning
---@field kind "invalid_entry"|"missing_folder"
---@field message string
---@field path? string

---@class WorkspaceBuildOpts
---@field is_dir? fun(path: string): boolean
---@field find_git_root? fun(path: string): string|nil
---@field cwd? string
---@field home? string
---@field is_windows? boolean

local M = {}

M.is_windows = package.config:sub(1, 1) == "\\"

---@generic T
---@param value T
---@return T
function M.deepcopy(value)
  if type(value) ~= "table" then
    return value
  end
  local copy = {}
  for k, v in pairs(value) do
    copy[M.deepcopy(k)] = M.deepcopy(v)
  end
  return copy
end

---@param value any
---@return boolean
function M.is_list(value)
  if type(value) ~= "table" then
    return false
  end
  local count = 0
  for k in pairs(value) do
    if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then
      return false
    end
    count = count + 1
  end
  for i = 1, count do
    if value[i] == nil then
      return false
    end
  end
  return true
end

---@param path string
---@param is_windows? boolean
---@return string
function M.path_key(path, is_windows)
  local win = is_windows
  if win == nil then
    win = M.is_windows
  end
  return win and path:lower() or path
end

---@param path string
---@return boolean
function M.is_absolute(path)
  if path:match("^[/\\]") then
    return true
  end
  if path:match("^[A-Za-z]:[/\\]") then
    return true
  end
  return false
end

---@param path string
---@param opts? { home?: string }
---@return string
function M.normalize_path(path, opts)
  if path == "" then
    return ""
  end

  local norm = path:gsub("\\", "/")

  if norm == "~" or norm:match("^~/") then
    local home = (opts and opts.home) or os.getenv("HOME") or os.getenv("USERPROFILE")
    if home and home ~= "" then
      home = home:gsub("\\", "/"):gsub("/+$", "")
      norm = home .. norm:sub(2)
    end
  end

  local prefix = ""
  local rest = norm

  local unc_prefix, unc_rest = norm:match("^(//[^/]+/[^/]+)(/?.*)$")
  if unc_prefix then
    prefix = unc_prefix .. "/"
    rest = unc_rest:gsub("^/+", "")
  else
    local drive = norm:match("^([A-Za-z]:)/")
    if drive then
      prefix = drive .. "/"
      rest = norm:sub(4)
    elseif norm:match("^[A-Za-z]:$") then
      return norm .. "/"
    elseif norm:sub(1, 1) == "/" then
      prefix = "/"
      rest = norm:sub(2)
    end
  end

  local parts = {}
  for segment in rest:gmatch("[^/]+") do
    if segment == "." then
      -- skip current-dir segment
    elseif segment == ".." then
      if #parts > 0 and parts[#parts] ~= ".." then
        parts[#parts] = nil
      elseif prefix == "" then
        parts[#parts + 1] = ".."
      end
    else
      parts[#parts + 1] = segment
    end
  end

  if prefix ~= "" then
    if #parts == 0 then
      return prefix
    end
    return prefix .. table.concat(parts, "/")
  end

  if #parts == 0 then
    return "."
  end
  return table.concat(parts, "/")
end

---@param path string
---@return string
function M.dirname(path)
  local norm = M.normalize_path(path)
  if norm == "/" or norm:match("^[A-Za-z]:/$") then
    return norm
  end
  local trimmed = norm:gsub("/+$", "")
  local last_slash = trimmed:match("^.*()/")
  if not last_slash then
    return "."
  end
  if last_slash == 1 then
    return "/"
  end
  local dir = trimmed:sub(1, last_slash - 1)
  if dir:match("^[A-Za-z]:$") then
    return dir .. "/"
  end
  return dir
end

---@param path string
---@return string
function M.basename(path)
  local norm = M.normalize_path(path)
  if norm == "/" or norm:match("^[A-Za-z]:/$") then
    return ""
  end
  local trimmed = norm:gsub("/+$", "")
  return trimmed:match("([^/]+)$") or ""
end

---@param path string
---@param base_dir? string
---@param opts? { cwd?: string, home?: string }
---@return string
function M.resolve_path(path, base_dir, opts)
  local expanded = path
  if expanded == "~" or expanded:match("^~[/\\]") then
    expanded = M.normalize_path(expanded, opts)
  end
  if M.is_absolute(expanded) then
    return M.normalize_path(expanded, opts)
  end
  if base_dir and base_dir ~= "" then
    return M.normalize_path(base_dir .. "/" .. expanded, opts)
  end
  if opts and opts.cwd and opts.cwd ~= "" then
    return M.normalize_path(opts.cwd .. "/" .. expanded, opts)
  end
  return M.normalize_path(expanded, opts)
end

---@param path string
---@return string
function M.default_folder_name(path)
  local base = M.basename(path)
  if base == "" then
    return path
  end
  return base
end

---@param file_path string
---@return string
function M.derive_workspace_name(file_path)
  local base = M.basename(file_path)
  if base == "" then
    base = file_path
  end
  local suffix = ".code-workspace"
  local stripped = base
  if #base > #suffix and base:sub(-#suffix):lower() == suffix then
    stripped = base:sub(1, -#suffix - 1)
  end
  if stripped == "" then
    return base
  end
  return stripped
end

---@param file_path string
---@param decoded table
---@param opts? WorkspaceBuildOpts
---@return WorkspaceState|nil, string|nil, WorkspaceWarning[]
function M.build_state(file_path, decoded, opts)
  opts = opts or {}
  local abs_file = M.resolve_path(file_path, nil, opts)

  if type(decoded) ~= "table" or not M.is_list(decoded.folders) then
    return nil, ("invalid workspace file %s: 'folders' must be an array"):format(abs_file), {}
  end

  local base_dir = M.dirname(abs_file)
  ---@type WorkspaceFolder[]
  local folders = {}
  ---@type WorkspaceWarning[]
  local warnings = {}

  for _, entry in ipairs(decoded.folders) do
    if type(entry) ~= "table" or type(entry.path) ~= "string" or entry.path == "" then
      warnings[#warnings + 1] = {
        kind = "invalid_entry",
        message = "workspace.nvim: skipping invalid folder entry",
      }
    else
      local resolved = M.resolve_path(entry.path, base_dir, opts)
      if opts.is_dir and not opts.is_dir(resolved) then
        warnings[#warnings + 1] = {
          kind = "missing_folder",
          path = resolved,
          message = ("workspace.nvim: skipping missing folder: %s"):format(resolved),
        }
      else
        local name = (type(entry.name) == "string" and entry.name ~= "") and entry.name
          or M.default_folder_name(resolved)
        local git_root = opts.find_git_root and opts.find_git_root(resolved) or nil
        if git_root then
          git_root = M.normalize_path(git_root, opts)
        end
        folders[#folders + 1] = {
          name = name,
          path = resolved,
          git_root = git_root,
        }
      end
    end
  end

  ---@type WorkspaceState
  local state = {
    file = abs_file,
    name = M.derive_workspace_name(abs_file),
    folders = folders,
  }

  return state, nil, warnings
end

---@param cwd string
---@param opts? { find_git_root?: fun(path: string): string|nil, home?: string }
---@return WorkspaceFolder
function M.build_fallback_folder(cwd, opts)
  opts = opts or {}
  local norm_cwd = M.normalize_path(cwd, opts)
  local git_root = opts.find_git_root and opts.find_git_root(norm_cwd) or nil
  if git_root then
    git_root = M.normalize_path(git_root, opts)
  end
  return {
    name = M.default_folder_name(norm_cwd),
    path = norm_cwd,
    git_root = git_root,
  }
end

---@param state WorkspaceState|nil
---@param fallback_cwd string
---@param opts? { find_git_root?: fun(path: string): string|nil, home?: string }
---@return WorkspaceFolder[]
function M.get_folders(state, fallback_cwd, opts)
  if state then
    return M.deepcopy(state.folders)
  end
  return { M.build_fallback_folder(fallback_cwd, opts) }
end

---@param folders WorkspaceFolder[]
---@param opts? { is_windows?: boolean }
---@return WorkspaceFolder[]
function M.get_repos(folders, opts)
  ---@type WorkspaceFolder[]
  local repos = {}
  local seen = {}
  local is_windows = opts and opts.is_windows

  for _, folder in ipairs(folders) do
    if folder.git_root then
      local key = M.path_key(folder.git_root, is_windows)
      if not seen[key] then
        seen[key] = true
        repos[#repos + 1] = M.deepcopy(folder)
      end
    end
  end

  return repos
end

---@param folders WorkspaceFolder[]
---@return string[]
function M.get_paths(folders)
  local paths = {}
  for i, folder in ipairs(folders) do
    paths[i] = folder.path
  end
  return paths
end

---@param recent_paths string[]
---@param cwd_paths string[]
---@param opts? { is_file?: fun(path: string): boolean, is_windows?: boolean }
---@return string[]
function M.merge_candidates(recent_paths, cwd_paths, opts)
  opts = opts or {}
  local candidates = {}
  local seen = {}

  for _, path in ipairs(recent_paths or {}) do
    local norm = M.normalize_path(path)
    if not opts.is_file or opts.is_file(norm) then
      local key = M.path_key(norm, opts.is_windows)
      if not seen[key] then
        seen[key] = true
        candidates[#candidates + 1] = norm
      end
    end
  end

  for _, path in ipairs(cwd_paths or {}) do
    local norm = M.normalize_path(path)
    local key = M.path_key(norm, opts.is_windows)
    if not seen[key] then
      seen[key] = true
      candidates[#candidates + 1] = norm
    end
  end

  return candidates
end

return M
