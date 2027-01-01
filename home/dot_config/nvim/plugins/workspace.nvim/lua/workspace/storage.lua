local model = require("workspace.core.model")

local M = {}

local uv = vim.uv or vim.loop

---@return string
function M.default_recent_file()
  return model.normalize_path(vim.fs.joinpath(vim.fn.stdpath("state"), "workspace_nvim_recent.json"))
end

---@param path string
---@return string|nil
function M.stat_type(path)
  local st = uv.fs_stat(path)
  return st and st.type or nil
end

---@param path string
---@return boolean
function M.is_file(path)
  return M.stat_type(path) == "file"
end

---@param path string
---@return boolean
function M.is_dir(path)
  return M.stat_type(path) == "directory"
end

---@param file_path string
---@return string|nil, string|nil
function M.read_file(file_path)
  local f, open_err = io.open(file_path, "rb")
  if not f then
    return nil, open_err or "unable to open file"
  end
  local content = f:read("*a")
  f:close()
  if not content then
    return nil, "unable to read file"
  end
  return content, nil
end

---@param recent_file string|nil
---@return string[]
function M.read_recent(recent_file)
  if not recent_file or recent_file == "" then
    return {}
  end
  if not M.is_file(recent_file) then
    return {}
  end
  local content = M.read_file(recent_file)
  if not content or content == "" then
    return {}
  end
  local ok, decoded = pcall(vim.json.decode, content)
  if not ok or type(decoded) ~= "table" or not vim.islist(decoded) then
    return {}
  end

  local result = {}
  local seen = {}
  for _, item in ipairs(decoded) do
    if type(item) == "string" and item ~= "" then
      local norm = model.normalize_path(item)
      local key = model.path_key(norm)
      if not seen[key] then
        seen[key] = true
        result[#result + 1] = norm
      end
    end
  end
  return result
end

---@param recent_file string|nil
---@param list string[]
function M.write_recent(recent_file, list)
  if not recent_file or recent_file == "" then
    return
  end
  local parent = vim.fs.dirname(recent_file)
  if parent and parent ~= "" then
    pcall(vim.fn.mkdir, parent, "p")
  end
  local ok_encode, encoded = pcall(vim.json.encode, list)
  if not ok_encode then
    return
  end
  local f = io.open(recent_file, "wb")
  if not f then
    return
  end
  f:write(encoded)
  f:close()
end

---@param recent_file string|nil
---@param abs_file string
---@param max_recent integer
function M.record_recent(recent_file, abs_file, max_recent)
  local limit = tonumber(max_recent) or 0
  if limit <= 0 then
    M.write_recent(recent_file, {})
    return
  end

  local norm_abs = model.normalize_path(abs_file)
  local updated = { norm_abs }
  if limit > 1 then
    local existing = M.read_recent(recent_file)
    local target_key = model.path_key(norm_abs)
    for _, item in ipairs(existing) do
      if model.path_key(item) ~= target_key then
        updated[#updated + 1] = item
        if #updated >= limit then
          break
        end
      end
    end
  end

  M.write_recent(recent_file, updated)
end

---@param cwd string
---@return string[]
function M.list_cwd_workspaces(cwd)
  local handle = uv.fs_scandir(cwd)
  if not handle then
    return {}
  end

  local found = {}
  while true do
    local name, entry_type = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if name:sub(-15):lower() == ".code-workspace" then
      local full = model.normalize_path(vim.fs.joinpath(cwd, name))
      if
        entry_type == "file"
        or (entry_type == nil and M.is_file(full))
        or (entry_type == "link" and M.is_file(full))
      then
        found[#found + 1] = full
      end
    end
  end

  table.sort(found)
  return found
end

return M
