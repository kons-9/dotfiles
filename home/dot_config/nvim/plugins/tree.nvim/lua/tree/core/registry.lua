-- Pure ID registry for tree.nvim file-operation backend.
-- Assigns zero-padded string IDs ("001", "002", ...) to entries and provides
-- lookup by ID or normalized path without any editor or UI dependencies.

local path_mod = require("tree.core.path")

local M = {}

local DEFAULT_IS_WINDOWS = path_mod.DEFAULT_IS_WINDOWS

M.normalize_path = path_mod.normalize_path
M.path_key = path_mod.path_key

---@class TreeRegistryEntry
---@field id string
---@field path string
---@field parent_path string
---@field name string
---@field is_dir boolean

---@class TreeRegistry
---@field _next_id integer
---@field _is_windows boolean
---@field _by_id table<string, TreeRegistryEntry>
---@field _by_path table<string, TreeRegistryEntry>
---@field _list TreeRegistryEntry[]
local Registry = {}
Registry.__index = Registry

---@param opts? { is_windows?: boolean }
---@return TreeRegistry
function M.new(opts)
  local is_windows = DEFAULT_IS_WINDOWS
  if opts and opts.is_windows ~= nil then
    is_windows = not not opts.is_windows
  end
  return setmetatable({
    _next_id = 1,
    _is_windows = is_windows,
    _by_id = {},
    _by_path = {},
    _list = {},
  }, Registry)
end

---@param entry { path: string, parent_path: string, name: string, is_dir: boolean }
---@return TreeRegistryEntry
function Registry:register(entry)
  assert(type(entry) == "table", "entry table is required")
  assert(type(entry.path) == "string" and entry.path ~= "", "entry.path is required")

  local norm_path = M.normalize_path(entry.path)
  local key = M.path_key(norm_path, self._is_windows)
  local existing = self._by_path[key]
  if existing then
    existing.parent_path = M.normalize_path(entry.parent_path or existing.parent_path)
    existing.name = entry.name or existing.name
    existing.is_dir = not not entry.is_dir
    return existing
  end

  local id = string.format("%03d", self._next_id)
  self._next_id = self._next_id + 1

  local record = {
    id = id,
    path = norm_path,
    parent_path = M.normalize_path(entry.parent_path or ""),
    name = entry.name or "",
    is_dir = not not entry.is_dir,
  }
  self._by_id[id] = record
  self._by_path[key] = record
  self._list[#self._list + 1] = record
  return record
end

---@param id string
---@return TreeRegistryEntry|nil
function Registry:get_by_id(id)
  if type(id) ~= "string" then
    return nil
  end
  return self._by_id[id]
end

---@param path string
---@return TreeRegistryEntry|nil
function Registry:get_by_path(path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  return self._by_path[M.path_key(path, self._is_windows)]
end

---@return TreeRegistryEntry[]
function Registry:entries()
  local out = {}
  for i = 1, #self._list do
    local e = self._list[i]
    out[i] = {
      id = e.id,
      path = e.path,
      parent_path = e.parent_path,
      name = e.name,
      is_dir = e.is_dir,
    }
  end
  return out
end

function Registry:clear()
  self._next_id = 1
  self._by_id = {}
  self._by_path = {}
  self._list = {}
end

return M
