local M = {}

local uv = vim.uv or vim.loop

--- Normalize a file or directory path with Windows-safe slash and drive handling.
---@param path any
---@param opts? { home?: string }
---@return string|nil
function M.normalize_path(path, opts)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  -- Ignore URI schemes (term://, oil://, fugitive://, etc.)
  if path:match("^[%a][%w+.-]*://") then
    return nil
  end

  local norm = path:gsub("\\", "/")

  -- Expand leading tilde if present
  if norm == "~" or norm:sub(1, 2) == "~/" then
    local home = opts and opts.home or vim.fn.expand("~")
    if type(home) == "string" and home ~= "" then
      home = home:gsub("\\", "/"):gsub("/+$", "")
      norm = home .. norm:sub(2)
    end
  end

  -- Preserve UNC leading // while collapsing redundant slashes elsewhere
  local is_unc = norm:sub(1, 2) == "//"
  if is_unc then
    norm = "//" .. norm:sub(3):gsub("/+", "/")
  else
    norm = norm:gsub("/+", "/")
  end

  -- Strip trailing slash unless root ("/" or "C:/")
  if #norm > 1 and not norm:match("^[%a]:/$") then
    norm = norm:gsub("/+$", "")
  end

  -- Uppercase Windows drive letter for consistent formatting
  norm = norm:gsub("^([%a]):", function(drive)
    return drive:upper() .. ":"
  end)

  return norm
end

--- Canonical comparison key (case-insensitive on Windows).
---@param norm_path string
---@param is_windows boolean
---@return string
function M.path_key(norm_path, is_windows)
  if is_windows then
    return norm_path:lower()
  end
  return norm_path
end

--- Check whether normalized file path is inside normalized directory path.
---@param file_norm string
---@param dir_norm string|nil
---@param is_windows boolean
---@return boolean, string|nil
function M.is_under_dir(file_norm, dir_norm, is_windows)
  if not dir_norm or dir_norm == "" then
    return false, nil
  end

  local file_key = M.path_key(file_norm, is_windows)
  local dir_key = M.path_key(dir_norm, is_windows)

  if dir_key:sub(-1) == "/" then
    if #file_key > #dir_key and file_key:sub(1, #dir_key) == dir_key then
      return true, file_norm:sub(#dir_norm + 1)
    end
    return false, nil
  end

  local prefix = dir_key .. "/"
  if #file_key > #prefix and file_key:sub(1, #prefix) == prefix then
    return true, file_norm:sub(#dir_norm + 2)
  end
  return false, nil
end

--- Replace home directory prefix with "~/" for display.
---@param file_norm string
---@param home_norm string|nil
---@param is_windows boolean
---@return string
function M.shorten_home(file_norm, home_norm, is_windows)
  local ok, rel = M.is_under_dir(file_norm, home_norm, is_windows)
  if ok and rel then
    return "~/" .. rel
  end
  return file_norm
end

--- Return true when path exists and is a regular file.
---@param path string
---@return boolean
function M.is_existing_file(path)
  local stat = uv.fs_stat(path)
  return stat ~= nil and stat.type == "file"
end

--- Collect existing MRU files from vim.v.oldfiles split into mru_cwd and mru_all.
---@param opts? { oldfiles?: string[], cwd?: string, limit?: integer, home?: string, is_windows?: boolean, is_file?: fun(path: string): boolean }
---@return { mru_cwd: { path: string, display: string }[], mru_all: { path: string, display: string }[], cwd: string|nil }
function M.collect(opts)
  opts = opts or {}

  local oldfiles = opts.oldfiles or vim.v.oldfiles or {}
  local limit = opts.limit ~= nil and opts.limit or 5
  local is_windows = opts.is_windows
  if is_windows == nil then
    is_windows = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
  end
  local home_raw = opts.home ~= nil and opts.home or vim.fn.expand("~")
  local cwd_raw = opts.cwd ~= nil and opts.cwd or vim.fn.getcwd()
  local is_file = opts.is_file or M.is_existing_file

  local home_norm = M.normalize_path(home_raw, { home = "" })
  local cwd_norm = M.normalize_path(cwd_raw, { home = home_norm })
  local cwd_display = cwd_norm and M.shorten_home(cwd_norm, home_norm, is_windows) or nil

  local mru_cwd = {}
  local mru_all = {}

  if limit <= 0 then
    return {
      mru_cwd = mru_cwd,
      mru_all = mru_all,
      cwd = cwd_display,
    }
  end

  local seen = {}

  for i = 1, #oldfiles do
    if #mru_cwd >= limit and #mru_all >= limit then
      break
    end

    local norm = M.normalize_path(oldfiles[i], { home = home_norm })
    if norm and not (is_windows and norm:sub(1, 2) == "//") then
      local key = M.path_key(norm, is_windows)
      if not seen[key] then
        seen[key] = true
        local in_cwd, rel = M.is_under_dir(norm, cwd_norm, is_windows)
        if not ((not in_cwd or #mru_cwd >= limit) and #mru_all >= limit) then
          if is_file(norm) then
            if in_cwd and #mru_cwd < limit then
              mru_cwd[#mru_cwd + 1] = {
                path = norm,
                display = rel,
              }
            elseif #mru_all < limit then
              mru_all[#mru_all + 1] = {
                path = norm,
                display = M.shorten_home(norm, home_norm, is_windows),
              }
            end
          end
        end
      end
    end
  end

  return {
    mru_cwd = mru_cwd,
    mru_all = mru_all,
    cwd = cwd_display,
  }
end

return M
