local M = {}

---@alias TermLayout "split"|"float"

---@class TermEntry
---@field id integer|string
---@field name string
---@field bufnr integer|nil
---@field height integer|nil
---@field layout TermLayout
---@field cmd string|string[]|nil

---@class TermRegistry
---@field _by_id table<integer|string, TermEntry>
---@field _by_name table<string, integer|string>
---@field _order (integer|string)[]
---@field _next_id integer
---@field _last_active_id integer|string|nil
local Registry = {}
Registry.__index = Registry

---@param layout any
---@return TermLayout
function M.normalize_layout(layout)
  if layout == "float" then
    return "float"
  end
  return "split"
end

---@param cmd string|string[]|nil
---@return string|string[]|nil
local function clone_cmd(cmd)
  if type(cmd) == "table" then
    local copy = {}
    for i = 1, #cmd do
      copy[i] = cmd[i]
    end
    return copy
  end
  return cmd
end

---@param entry TermEntry
---@return TermEntry
local function clone_entry(entry)
  return {
    id = entry.id,
    name = entry.name,
    bufnr = entry.bufnr,
    height = entry.height,
    layout = entry.layout,
    cmd = clone_cmd(entry.cmd),
  }
end

---@param id integer|string
---@param order (integer|string)[]
local function remove_from_order(id, order)
  for i = 1, #order do
    if order[i] == id then
      table.remove(order, i)
      return
    end
  end
end

---Create a new empty terminal registry.
---@return TermRegistry
function M.new()
  return setmetatable({
    _by_id = {},
    _by_name = {},
    _order = {},
    _next_id = 1,
    _last_active_id = nil,
  }, Registry)
end

---Add or upsert a terminal entry in the registry.
---@param entry { id?: integer|string, name?: string, bufnr?: integer|nil, height?: integer|nil, layout?: TermLayout, cmd?: string|string[]|nil }
---@return TermEntry
function Registry:add(entry)
  entry = entry or {}

  local id = entry.id
  if id == nil then
    id = self._next_id
    self._next_id = self._next_id + 1
  elseif type(id) == "number" and id >= self._next_id then
    self._next_id = math.floor(id) + 1
  end

  local existing = self._by_id[id]
  if existing and existing.name and self._by_name[existing.name] == id then
    self._by_name[existing.name] = nil
  end

  local name = entry.name
  if type(name) ~= "string" or name == "" then
    name = (existing and existing.name) or ("term-" .. tostring(id))
  end

  local cmd = entry.cmd
  if cmd == nil and existing then
    cmd = existing.cmd
  end

  local stored = {
    id = id,
    name = name,
    bufnr = entry.bufnr,
    height = entry.height,
    layout = M.normalize_layout(entry.layout or (existing and existing.layout)),
    cmd = clone_cmd(cmd),
  }

  if not existing then
    self._order[#self._order + 1] = id
  end

  self._by_id[id] = stored
  self._by_name[stored.name] = id

  return clone_entry(stored)
end

---Update fields of an existing entry by id or name.
---@param key integer|string
---@param patch { name?: string, bufnr?: integer|nil, height?: integer|nil, layout?: TermLayout, cmd?: string|string[]|nil }
---@return TermEntry|nil
function Registry:update(key, patch)
  local current = self:_resolve(key)
  if not current then
    return nil
  end
  patch = patch or {}

  if patch.name ~= nil and type(patch.name) == "string" and patch.name ~= "" and patch.name ~= current.name then
    if self._by_name[current.name] == current.id then
      self._by_name[current.name] = nil
    end
    current.name = patch.name
    self._by_name[current.name] = current.id
  end

  if patch.bufnr ~= nil then
    current.bufnr = patch.bufnr
  end
  if patch.height ~= nil then
    current.height = patch.height
  end
  if patch.layout ~= nil then
    current.layout = M.normalize_layout(patch.layout)
  end
  if patch.cmd ~= nil then
    current.cmd = clone_cmd(patch.cmd)
  end

  return clone_entry(current)
end

---Clear the stored buffer number for an entry.
---@param key integer|string
---@return TermEntry|nil
function Registry:clear_bufnr(key)
  local current = self:_resolve(key)
  if not current then
    return nil
  end
  current.bufnr = nil
  return clone_entry(current)
end

---Internal lookup returning the stored reference.
---@param key integer|string|nil
---@return TermEntry|nil
function Registry:_resolve(key)
  if key == nil then
    return nil
  end
  local by_id = self._by_id[key]
  if by_id then
    return by_id
  end
  if type(key) == "string" then
    local mapped_id = self._by_name[key]
    if mapped_id ~= nil then
      return self._by_id[mapped_id]
    end
  end
  return nil
end

---Look up a terminal entry by id or name.
---@param key integer|string|nil
---@return TermEntry|nil
function Registry:get(key)
  local entry = self:_resolve(key)
  if not entry then
    return nil
  end
  return clone_entry(entry)
end

---Look up a terminal entry by id.
---@param id integer|string
---@return TermEntry|nil
function Registry:get_by_id(id)
  local entry = self._by_id[id]
  return entry and clone_entry(entry) or nil
end

---Look up a terminal entry by name.
---@param name string
---@return TermEntry|nil
function Registry:get_by_name(name)
  local id = self._by_name[name]
  if id == nil then
    return nil
  end
  local entry = self._by_id[id]
  return entry and clone_entry(entry) or nil
end

---Look up a terminal entry by buffer number.
---@param bufnr integer
---@return TermEntry|nil
function Registry:get_by_bufnr(bufnr)
  if bufnr == nil then
    return nil
  end
  for i = 1, #self._order do
    local entry = self._by_id[self._order[i]]
    if entry and entry.bufnr == bufnr then
      return clone_entry(entry)
    end
  end
  return nil
end

---Remove a terminal entry by id or name.
---@param key integer|string
---@return TermEntry|nil
function Registry:remove(key)
  local entry = self:_resolve(key)
  if not entry then
    return nil
  end

  local removed = clone_entry(entry)
  self._by_id[entry.id] = nil
  if self._by_name[entry.name] == entry.id then
    self._by_name[entry.name] = nil
  end
  remove_from_order(entry.id, self._order)

  if self._last_active_id == entry.id then
    self._last_active_id = self._order[#self._order]
  end

  return removed
end

---Return all registered entries in insertion order.
---@return TermEntry[]
function Registry:list()
  local result = {}
  for i = 1, #self._order do
    local entry = self._by_id[self._order[i]]
    if entry then
      result[#result + 1] = clone_entry(entry)
    end
  end
  return result
end

---Record the most recently active terminal entry.
---@param key integer|string|nil
---@return boolean
function Registry:set_last_active(key)
  local entry = self:_resolve(key)
  if not entry then
    return false
  end
  self._last_active_id = entry.id
  return true
end

---Return the most recently active terminal entry, if any.
---@return TermEntry|nil
function Registry:get_last_active()
  if self._last_active_id == nil then
    return nil
  end
  local entry = self._by_id[self._last_active_id]
  return entry and clone_entry(entry) or nil
end

---Remove all entries and reset registry state.
function Registry:clear()
  self._by_id = {}
  self._by_name = {}
  self._order = {}
  self._next_id = 1
  self._last_active_id = nil
end

return M
