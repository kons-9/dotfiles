-- Pure path manipulation helpers for the tree core layer.
-- Zero editor or UI dependencies.

local M = {}

M.DEFAULT_IS_WINDOWS = package.config:sub(1, 1) == "\\"

---@param path string
---@return string
function M.normalize_path(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end
  local p = path:gsub("\\", "/")
  if p:sub(1, 2) == "//" then
    p = "//" .. p:sub(3):gsub("/+", "/")
  else
    p = p:gsub("/+", "/")
  end
  if #p > 1 and not p:match("^%a:/$") then
    p = p:gsub("/+$", "")
  end
  return p
end

---@param path string
---@param is_windows? boolean
---@return string
function M.path_key(path, is_windows)
  local p = M.normalize_path(path)
  if is_windows == nil then
    is_windows = M.DEFAULT_IS_WINDOWS
  end
  if is_windows then
    return p:lower()
  end
  return p
end

---@param ... string
---@return string
function M.join_path(...)
  local parts = {}
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    if type(v) == "string" and v ~= "" then
      local nv = M.normalize_path(v)
      if nv ~= "" then
        parts[#parts + 1] = nv
      end
    end
  end
  if #parts == 0 then
    return ""
  end
  return M.normalize_path(table.concat(parts, "/"))
end

---@param path string
---@return string
function M.dirname(path)
  local p = M.normalize_path(path)
  if p == "" or p == "/" or p:match("^%a:/$") then
    return p
  end
  local dir = p:match("^(.*)/[^/]+$")
  if not dir or dir == "" then
    return p:sub(1, 1) == "/" and "/" or "."
  end
  if dir:match("^%a:$") then
    return dir .. "/"
  end
  return dir
end

---@param path string
---@return string
function M.basename(path)
  local p = M.normalize_path(path)
  if p == "" or p == "/" or p:match("^%a:/$") then
    return p
  end
  return p:match("([^/]+)$") or p
end

return M
