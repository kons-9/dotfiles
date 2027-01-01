---@class SessionMetadata
---@field workspace_file? string
---@field extra? any

---@class SessionPaths
---@field name string
---@field encoded string
---@field session_file string
---@field meta_file string

---@class SessionPathOpts
---@field home? string
---@field is_windows? boolean

local M = {}

M.is_windows = package.config:sub(1, 1) == "\\"

local WINDOWS_RESERVED_BASES = {
  con = true,
  prn = true,
  aux = true,
  nul = true,
  com1 = true,
  com2 = true,
  com3 = true,
  com4 = true,
  com5 = true,
  com6 = true,
  com7 = true,
  com8 = true,
  com9 = true,
  lpt1 = true,
  lpt2 = true,
  lpt3 = true,
  lpt4 = true,
  lpt5 = true,
  lpt6 = true,
  lpt7 = true,
  lpt8 = true,
  lpt9 = true,
}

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

---@param value string
---@return string
function M.trim(value)
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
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
---@param opts? SessionPathOpts
---@return string
function M.normalize_path(path, opts)
  if type(path) ~= "string" or path == "" then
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
      prefix = drive:upper() .. "/"
      rest = norm:sub(4)
    elseif norm:match("^[A-Za-z]:$") then
      return norm:upper() .. "/"
    elseif norm:sub(1, 1) == "/" then
      prefix = "/"
      rest = norm:sub(2)
    end
  end

  local parts = {}
  for part in rest:gmatch("[^/]+") do
    if part == "." then
      -- skip current-dir segment
    elseif part == ".." then
      if #parts > 0 and parts[#parts] ~= ".." then
        table.remove(parts)
      elseif prefix == "" then
        parts[#parts + 1] = ".."
      end
    else
      parts[#parts + 1] = part
    end
  end

  local joined = prefix .. table.concat(parts, "/")
  if joined == "" then
    return prefix ~= "" and prefix or "."
  end
  return joined
end

---@param name string
---@return string|nil, string|nil
function M.encode_filename(name)
  if type(name) ~= "string" or name == "" then
    return nil, "session name is required"
  end

  local encoded = name:gsub("([^A-Za-z0-9._%-])", function(ch)
    return string.format("%%%02X", string.byte(ch))
  end)

  if encoded:sub(1, 1) == "." then
    encoded = "%2E" .. encoded:sub(2)
  end
  if encoded:sub(-1) == "." then
    encoded = encoded:sub(1, -2) .. "%2E"
  end

  local base = (encoded:match("^([^%.]+)") or encoded):lower()
  if WINDOWS_RESERVED_BASES[base] then
    encoded = string.format("%%%02X", string.byte(encoded, 1)) .. encoded:sub(2)
  end

  return encoded, nil
end

---@param encoded string
---@return string
function M.decode_filename(encoded)
  if type(encoded) ~= "string" then
    return ""
  end
  return (encoded:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

---@param filename string
---@return string|nil
function M.parse_session_filename(filename)
  if type(filename) ~= "string" then
    return nil
  end
  local stem = filename:match("^(.+)%.vim$")
  if not stem or stem == "" then
    return nil
  end
  return M.decode_filename(stem)
end

---@param name? string
---@param cwd string
---@param opts? SessionPathOpts
---@return string|nil, string|nil
function M.resolve_session_name(name, cwd, opts)
  if type(name) == "string" then
    local trimmed = M.trim(name)
    if trimmed ~= "" then
      return trimmed, nil
    end
  end

  local normalized_cwd = M.normalize_path(cwd, opts)
  if normalized_cwd == "" then
    return nil, "unable to resolve session name from empty cwd"
  end
  return normalized_cwd, nil
end

---@param root_dir string
---@param session_name string
---@param opts? SessionPathOpts
---@return SessionPaths|nil, string|nil
function M.session_paths(root_dir, session_name, opts)
  if type(root_dir) ~= "string" or M.trim(root_dir) == "" then
    return nil, "root_dir is required"
  end
  local encoded, err = M.encode_filename(session_name)
  if not encoded then
    return nil, err
  end
  local norm_root = M.normalize_path(root_dir, opts):gsub("/+$", "")
  if norm_root == "" then
    norm_root = "/"
  end
  local base = norm_root == "/" and ("/" .. encoded) or (norm_root .. "/" .. encoded)
  return {
    name = session_name,
    encoded = encoded,
    session_file = base .. ".vim",
    meta_file = base .. ".json",
  }, nil
end

---@param opts? { workspace_file?: string, extra?: any, home?: string }
---@return SessionMetadata
function M.build_metadata(opts)
  local meta = {}
  if type(opts) ~= "table" then
    return meta
  end
  if type(opts.workspace_file) == "string" and M.trim(opts.workspace_file) ~= "" then
    meta.workspace_file = M.normalize_path(opts.workspace_file, opts)
  end
  if opts.extra ~= nil then
    meta.extra = M.deepcopy(opts.extra)
  end
  return meta
end

---@param decoded any
---@param opts? SessionPathOpts
---@return SessionMetadata|nil, string|nil
function M.validate_metadata(decoded, opts)
  if type(decoded) ~= "table" then
    return nil, "invalid metadata: expected JSON object"
  end

  local meta = {}
  if decoded.workspace_file ~= nil then
    if type(decoded.workspace_file) ~= "string" then
      return nil, "invalid metadata: workspace_file must be a string"
    end
    if M.trim(decoded.workspace_file) ~= "" then
      meta.workspace_file = M.normalize_path(decoded.workspace_file, opts)
    end
  end

  if decoded.extra ~= nil then
    meta.extra = M.deepcopy(decoded.extra)
  end

  return meta, nil
end

---@param meta SessionMetadata|nil
---@return boolean
function M.has_metadata(meta)
  if type(meta) ~= "table" then
    return false
  end
  return meta.workspace_file ~= nil or meta.extra ~= nil
end

---@param dir string
---@param suppressed_dirs? string[]
---@param opts? SessionPathOpts
---@return boolean
function M.is_suppressed_dir(dir, suppressed_dirs, opts)
  if type(dir) ~= "string" or dir == "" or type(suppressed_dirs) ~= "table" then
    return false
  end

  local is_win = opts and opts.is_windows
  local norm_dir = M.normalize_path(dir, opts)
  local dir_key = M.path_key(norm_dir, is_win)

  for _, entry in ipairs(suppressed_dirs) do
    if type(entry) == "string" and M.trim(entry) ~= "" then
      local raw = entry:gsub("\\", "/")
      local prefix_glob = raw:match("^(.-)/%*$")
      if prefix_glob then
        local norm_base = M.normalize_path(prefix_glob == "" and "/" or prefix_glob, opts)
        local base_key = M.path_key(norm_base, is_win)
        if base_key == "/" then
          if dir_key:sub(1, 1) == "/" then
            return true
          end
        else
          local base_prefix = base_key:gsub("/+$", "") .. "/"
          if dir_key == base_key or dir_key:sub(1, #base_prefix) == base_prefix then
            return true
          end
        end
      else
        local norm_entry = M.normalize_path(raw, opts)
        if dir_key == M.path_key(norm_entry, is_win) then
          return true
        end
      end
    end
  end

  return false
end

return M
