-- Pure diff planner for tree.nvim file-operation backend.
-- Computes an ordered, collision-safe list of filesystem operations
-- (create, move, copy, delete) from before/after entry snapshots.
-- Zero editor or UI dependencies.

local path_mod = require("tree.core.path")

local M = {}

local DEFAULT_IS_WINDOWS = path_mod.DEFAULT_IS_WINDOWS
local normalize_path = path_mod.normalize_path
local path_key = path_mod.path_key
local join_path = path_mod.join_path
local dirname = path_mod.dirname
local basename = path_mod.basename

---@param path string
---@return integer
local function path_depth(path)
  local p = normalize_path(path)
  if p == "" or p == "/" or p:match("^%a:/$") then
    return 0
  end
  local count = 0
  for _ in p:gmatch("/") do
    count = count + 1
  end
  return count
end

---@param child string
---@param parent string
---@param is_windows boolean
---@return boolean
local function is_descendant(child, parent, is_windows)
  local ck = path_key(child, is_windows)
  local pk = path_key(parent, is_windows)
  if pk == "" or ck == "" or ck == pk then
    return false
  end
  if pk:sub(-1) == "/" then
    return ck:sub(1, #pk) == pk
  end
  return ck:sub(1, #pk + 1) == pk .. "/"
end

---@param child string
---@param old_prefix string
---@param new_prefix string
---@param is_windows boolean
---@return string|nil
local function remap_descendant(child, old_prefix, new_prefix, is_windows)
  if not is_descendant(child, old_prefix, is_windows) then
    return nil
  end
  local norm_child = normalize_path(child)
  local norm_old = normalize_path(old_prefix)
  local norm_new = normalize_path(new_prefix)
  local suffix
  if norm_old:sub(-1) == "/" then
    suffix = norm_child:sub(#norm_old + 1)
  else
    suffix = norm_child:sub(#norm_old + 2)
  end
  return join_path(norm_new, suffix)
end

---@param name string
---@return boolean, string|nil
local function validate_name(name)
  if type(name) ~= "string" then
    return false, "entry name must be a string"
  end
  local trimmed = name:gsub("^%s+", ""):gsub("%s+$", "")
  if trimmed == "" then
    return false, "entry name cannot be empty"
  end
  local norm = trimmed:gsub("\\", "/")
  if norm:sub(1, 1) == "/" or norm:match("^%a:") then
    return false, "entry name must be relative: " .. name
  end
  for seg in norm:gmatch("[^/]+") do
    if seg == "." or seg == ".." then
      return false, "invalid path segment in entry name: " .. name
    end
  end
  return true, nil
end

---@class TreePlanOp
---@field op "create"|"move"|"copy"|"delete"
---@field target? string
---@field src? string
---@field dst? string
---@field is_dir boolean

---@param before_entries { id: string, path: string, parent_path: string, name: string, is_dir: boolean }[]
---@param after_entries { id: string|nil, parent_path: string, name: string, is_dir: boolean }[]
---@param opts? { is_windows?: boolean, temp_prefix?: string }
---@return TreePlanOp[]|nil, string|nil
function M.plan(before_entries, after_entries, opts)
  opts = opts or {}
  local is_windows = DEFAULT_IS_WINDOWS
  if opts.is_windows ~= nil then
    is_windows = not not opts.is_windows
  end
  local temp_prefix = opts.temp_prefix or ".tree_tmp_"

  before_entries = before_entries or {}
  after_entries = after_entries or {}

  -- Index original visible entries.
  local before_list = {}
  local before_by_id = {}
  local used_keys = {}

  for i = 1, #before_entries do
    local e = before_entries[i]
    local norm_path = normalize_path(e.path)
    local item = {
      index = i,
      id = e.id,
      path = norm_path,
      parent_path = normalize_path(e.parent_path or dirname(norm_path)),
      name = e.name or basename(norm_path),
      is_dir = not not e.is_dir,
    }
    before_list[i] = item
    before_by_id[item.id] = item
    used_keys[path_key(norm_path, is_windows)] = true
  end

  -- Validate after_entries and detect duplicate destinations / invalid nesting.
  local seen_dest = {}
  local dest_is_dir = {}
  local all_after_dests = {}
  local occurrences = {}
  local create_specs = {}

  for i = 1, #after_entries do
    local a = after_entries[i]
    local ok, nerr = validate_name(a.name)
    if not ok then
      return nil, nerr
    end

    local parent = normalize_path(a.parent_path or "")
    local clean_name = a.name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("/+$", "")
    local dest = join_path(parent, clean_name)
    local dk = path_key(dest, is_windows)

    if seen_dest[dk] then
      return nil, "duplicate destination conflict: " .. dest
    end
    seen_dest[dk] = true
    used_keys[dk] = true

    local entry_is_dir
    if a.id ~= nil then
      local orig = before_by_id[a.id]
      if not orig then
        return nil, "unknown entry id: " .. tostring(a.id)
      end
      entry_is_dir = orig.is_dir
      local list = occurrences[a.id]
      if not list then
        list = {}
        occurrences[a.id] = list
      end
      list[#list + 1] = { dest = dest, index = i }
    else
      entry_is_dir = not not a.is_dir
      create_specs[#create_specs + 1] = {
        target = dest,
        is_dir = entry_is_dir,
        index = i,
        emitted = false,
      }
    end

    dest_is_dir[dk] = entry_is_dir
    all_after_dests[#all_after_dests + 1] = { dest = dest, is_dir = entry_is_dir }
  end

  -- Ensure no destination is placed inside a file destination.
  for i = 1, #all_after_dests do
    local item = all_after_dests[i]
    local p = dirname(item.dest)
    while p ~= "" and p ~= "." and p ~= item.dest do
      local pk = path_key(p, is_windows)
      if dest_is_dir[pk] == false then
        return nil, "destination parent is a file: " .. item.dest
      end
      local next_p = dirname(p)
      if next_p == p then
        break
      end
      p = next_p
    end
  end

  -- Classify before entries into delete / move(stay) / copy.
  local to_delete = {}
  local to_delete_set = {}
  local primary_target = {}
  local copy_specs = {}

  for i = 1, #before_list do
    local orig = before_list[i]
    local occ = occurrences[orig.id]
    if not occ or #occ == 0 then
      to_delete[#to_delete + 1] = orig
      to_delete_set[orig.id] = true
    elseif #occ == 1 then
      local dest = occ[1].dest
      if orig.is_dir and is_descendant(dest, orig.path, is_windows) then
        return nil, "cannot move directory into itself: " .. orig.path .. " -> " .. dest
      end
      primary_target[orig.id] = dest
    else
      -- Multiple occurrences of the same ID.
      local kept_idx = nil
      for j = 1, #occ do
        if occ[j].dest == orig.path then
          kept_idx = j
          break
        end
      end
      local primary_idx = kept_idx or 1
      local p_dest = occ[primary_idx].dest
      if orig.is_dir and is_descendant(p_dest, orig.path, is_windows) then
        return nil, "cannot move directory into itself: " .. orig.path .. " -> " .. p_dest
      end
      primary_target[orig.id] = p_dest

      for j = 1, #occ do
        if j ~= primary_idx then
          local c_dest = occ[j].dest
          if orig.is_dir and is_descendant(c_dest, orig.path, is_windows) then
            return nil, "cannot copy directory into itself: " .. orig.path .. " -> " .. c_dest
          end
          copy_specs[#copy_specs + 1] = {
            src_id = orig.id,
            dst = c_dest,
            is_dir = orig.is_dir,
            index = occ[j].index,
          }
        end
      end
    end
  end

  -- Live path tracking state.
  local cur_path = {}
  local alive = {}
  for i = 1, #before_list do
    local orig = before_list[i]
    cur_path[orig.id] = orig.path
    alive[orig.id] = true
  end

  local ops = {}
  local tmp_counter = 0

  ---@param base_dir string
  ---@param base_name string
  ---@return string
  local function alloc_temp_path(base_dir, base_name)
    while true do
      tmp_counter = tmp_counter + 1
      local candidate = join_path(base_dir, temp_prefix .. tostring(tmp_counter) .. "_" .. base_name)
      local ck = path_key(candidate, is_windows)
      if not used_keys[ck] then
        used_keys[ck] = true
        return candidate
      end
    end
  end

  ---@param id string
  ---@param dst string
  local function emit_move(id, dst)
    local orig = before_by_id[id]
    local src = cur_path[id]
    ops[#ops + 1] = {
      op = "move",
      src = src,
      dst = dst,
      is_dir = orig.is_dir,
    }
    cur_path[id] = dst
    used_keys[path_key(dst, is_windows)] = true
    if orig.is_dir then
      for i = 1, #before_list do
        local other = before_list[i]
        if other.id ~= id and alive[other.id] then
          local remapped = remap_descendant(cur_path[other.id], src, dst, is_windows)
          if remapped then
            cur_path[other.id] = remapped
          end
        end
      end
    end
  end

  -- Step 1: Evacuate kept/moved entries currently inside any directory scheduled for deletion.
  local kept_entries = {}
  for i = 1, #before_list do
    local orig = before_list[i]
    if not to_delete_set[orig.id] then
      kept_entries[#kept_entries + 1] = orig
    end
  end
  table.sort(kept_entries, function(a, b)
    local da, db = path_depth(cur_path[a.id]), path_depth(cur_path[b.id])
    if da ~= db then
      return da < db
    end
    return a.index < b.index
  end)

  for i = 1, #kept_entries do
    local entry = kept_entries[i]
    local topmost_deleted_dir = nil
    for j = 1, #to_delete do
      local del = to_delete[j]
      if del.is_dir and is_descendant(cur_path[entry.id], cur_path[del.id], is_windows) then
        if not topmost_deleted_dir or path_depth(cur_path[del.id]) < path_depth(cur_path[topmost_deleted_dir.id]) then
          topmost_deleted_dir = del
        end
      end
    end
    if topmost_deleted_dir then
      local safe_dir = dirname(cur_path[topmost_deleted_dir.id])
      local tmp = alloc_temp_path(safe_dir, basename(cur_path[entry.id]))
      emit_move(entry.id, tmp)
    end
  end

  -- Step 2: Emit deletes (pruning descendants covered by a deleted ancestor dir).
  local pruned_deletes = {}
  for i = 1, #to_delete do
    local del = to_delete[i]
    local covered = false
    for j = 1, #to_delete do
      if i ~= j then
        local other = to_delete[j]
        if other.is_dir and is_descendant(cur_path[del.id], cur_path[other.id], is_windows) then
          covered = true
          break
        end
      end
    end
    if not covered then
      pruned_deletes[#pruned_deletes + 1] = del
    end
  end
  table.sort(pruned_deletes, function(a, b)
    local da, db = path_depth(cur_path[a.id]), path_depth(cur_path[b.id])
    if da ~= db then
      return da > db
    end
    return a.index < b.index
  end)

  for i = 1, #pruned_deletes do
    local del = pruned_deletes[i]
    ops[#ops + 1] = {
      op = "delete",
      target = cur_path[del.id],
      is_dir = del.is_dir,
    }
  end
  for i = 1, #to_delete do
    alive[to_delete[i].id] = false
  end

  -- Helper: check if a path collides with any currently alive entry.
  ---@param target_path string
  ---@return boolean
  local function is_path_occupied_by_alive(target_path)
    local tk = path_key(target_path, is_windows)
    for i = 1, #before_list do
      local e = before_list[i]
      if alive[e.id] then
        local ek = path_key(cur_path[e.id], is_windows)
        if ek == tk or is_descendant(cur_path[e.id], target_path, is_windows) then
          return true
        end
        if is_descendant(target_path, cur_path[e.id], is_windows) then
          if not e.is_dir or cur_path[e.id] ~= primary_target[e.id] then
            return true
          end
        end
      end
    end
    return false
  end

  -- Step 3: Emit unoccupied new directory creates before moves so parent dirs exist.
  table.sort(create_specs, function(a, b)
    local da, db = path_depth(a.target), path_depth(b.target)
    if da ~= db then
      return da < db
    end
    if a.is_dir ~= b.is_dir then
      return a.is_dir
    end
    return a.index < b.index
  end)

  for i = 1, #create_specs do
    local c = create_specs[i]
    if c.is_dir and not is_path_occupied_by_alive(c.target) then
      ops[#ops + 1] = {
        op = "create",
        target = c.target,
        is_dir = true,
      }
      c.emitted = true
    end
  end

  -- Step 4: Resolve all pending moves with parent-first ordering and temp-hop cycle breaking.
  ---@param id string
  ---@return boolean
  local function can_move_directly(id)
    local src = cur_path[id]
    local dst = primary_target[id]
    local sk = path_key(src, is_windows)
    local dk = path_key(dst, is_windows)

    -- Windows case-only rename collides with itself -> needs temp hop.
    if sk == dk then
      return false
    end
    -- Cannot directly move an entry onto its own ancestor or descendant.
    if is_descendant(src, dst, is_windows) or is_descendant(dst, src, is_windows) then
      return false
    end

    for i = 1, #before_list do
      local other = before_list[i]
      if other.id ~= id and alive[other.id] then
        local osrc = cur_path[other.id]
        -- Descendants of `id` move together with `id`, so they do not block `id`.
        if not (before_by_id[id].is_dir and is_descendant(osrc, src, is_windows)) then
          local ok = path_key(osrc, is_windows)
          if ok == dk then
            return false
          end
          if is_descendant(osrc, dst, is_windows) then
            return false
          end
          if is_descendant(dst, osrc, is_windows) then
            if not other.is_dir or osrc ~= primary_target[other.id] then
              return false
            end
          end
        end
      end
    end

    return true
  end

  while true do
    local pending = {}
    for i = 1, #before_list do
      local e = before_list[i]
      if alive[e.id] and cur_path[e.id] ~= primary_target[e.id] then
        pending[#pending + 1] = e
      end
    end
    if #pending == 0 then
      break
    end

    -- Shallowest source first so moving a parent dir automatically moves its children.
    table.sort(pending, function(a, b)
      local da, db = path_depth(cur_path[a.id]), path_depth(cur_path[b.id])
      if da ~= db then
        return da < db
      end
      return a.index < b.index
    end)

    local moved_any = false
    for i = 1, #pending do
      local cand = pending[i]
      if can_move_directly(cand.id) then
        emit_move(cand.id, primary_target[cand.id])
        moved_any = true
        break
      end
    end

    if not moved_any then
      -- Break swap cycle or case-only rename with a temporary path hop.
      local pivot = pending[1]
      local psrc = cur_path[pivot.id]
      local tmp = alloc_temp_path(dirname(psrc), basename(psrc))
      emit_move(pivot.id, tmp)
    end
  end

  -- Step 5: Emit copy operations from the settled source paths.
  table.sort(copy_specs, function(a, b)
    return a.index < b.index
  end)
  for i = 1, #copy_specs do
    local c = copy_specs[i]
    ops[#ops + 1] = {
      op = "copy",
      src = cur_path[c.src_id],
      dst = c.dst,
      is_dir = c.is_dir,
    }
  end

  -- Step 6: Emit remaining create operations (files and previously-occupied dirs).
  for i = 1, #create_specs do
    local c = create_specs[i]
    if not c.emitted then
      ops[#ops + 1] = {
        op = "create",
        target = c.target,
        is_dir = c.is_dir,
      }
      c.emitted = true
    end
  end

  return ops, nil
end

return M
