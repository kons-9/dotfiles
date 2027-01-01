-- Pure snapshot ID generation/parsing, ref naming, and base ref resolution.
-- Strictly pure: no dependency on ui, editor, or integrations.

local M = {}

M.REF_PREFIX = "refs/worktree/ai-review/snapshots/"
M.LATEST_REF = "refs/worktree/ai-review/latest"
M.EMPTY_TREE_OID = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

local state = {
  ---@type string?
  selected_base = nil,
  seq = 0,
}

---@param s string
---@param prefix string
---@return boolean
local function starts_with(s, prefix)
  return type(s) == "string" and s:sub(1, #prefix) == prefix
end

--- Generate a shared snapshot ID: YYYYMMDD-HHMMSS-<4hex>.
---@param opts? { timestamp?: string, entropy?: number }
---@return string
function M.generate_id(opts)
  opts = opts or {}
  state.seq = (state.seq + 1) % 65536

  local entropy = opts.entropy
  if entropy == nil then
    entropy = math.floor(os.clock() * 1e6)
  end

  local low16 = math.floor(entropy) % 65536
  local mixed
  if type(_G.bit) == "table" and type(_G.bit.bxor) == "function" then
    mixed = _G.bit.band(_G.bit.bxor(_G.bit.band(low16, 0xffff), state.seq * 2654435761), 0xffff)
  else
    mixed = (low16 + (state.seq * 40503)) % 65536
  end

  local hex4 = string.format("%04x", mixed)
  local timestamp = opts.timestamp or os.date("%Y%m%d-%H%M%S")
  return string.format("%s-%s", timestamp, hex4)
end

--- Check whether a string matches the snapshot ID format.
---@param id string
---@return boolean
function M.is_valid_id(id)
  return type(id) == "string" and id:match("^%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-%x%x%x%x$") ~= nil
end

--- Build the full snapshot ref name from a snapshot ID.
---@param id string
---@return string
function M.make_ref(id)
  if starts_with(id, M.REF_PREFIX) then
    return id
  end
  return M.REF_PREFIX .. id
end

--- Parse the snapshot ID out of a full snapshot ref name, or nil if not a snapshot ref.
---@param ref string
---@return string?
function M.parse_ref(ref)
  if starts_with(ref, M.REF_PREFIX) then
    local id = ref:sub(#M.REF_PREFIX + 1)
    return id ~= "" and id or nil
  end
  return nil
end

--- Return a short display name for a base ref (stripping REF_PREFIX when present).
---@param ref string
---@return string
function M.short_base_name(ref)
  local id = M.parse_ref(ref)
  return id or ref
end

--- Normalize a base selector ("HEAD", snapshot ID, full ref, or nil/""/"latest" for auto).
---@param id_or_head? string
---@return string?
function M.normalize_base(id_or_head)
  if id_or_head == nil or id_or_head == "" or id_or_head == "latest" then
    return nil
  end
  if id_or_head == "HEAD" then
    return "HEAD"
  end
  if starts_with(id_or_head, M.REF_PREFIX) or id_or_head == M.LATEST_REF then
    return id_or_head
  end
  return M.REF_PREFIX .. id_or_head
end

--- Set the explicitly selected base ref (nil resets to auto-latest).
---@param id_or_head? string
---@return string?
function M.set_selected_base(id_or_head)
  state.selected_base = M.normalize_base(id_or_head)
  return state.selected_base
end

--- Get the explicitly selected base ref, or nil when in auto mode.
---@return string?
function M.get_selected_base()
  return state.selected_base
end

--- Reset explicit base selection (e.g. when workspace changes).
function M.reset_base()
  state.selected_base = nil
end

--- Parse `git for-each-ref` tab-delimited output for one repository and merge into `by_id`.
--- Expected format: `%(refname)\t%(objectname)\t%(creatordate:iso-strict)\t%(subject)`.
---@param repo_root string
---@param raw_stdout string
---@param by_id table<string, table>
function M.parse_for_each_ref(repo_root, raw_stdout, by_id)
  if not raw_stdout or raw_stdout == "" then
    return
  end
  for line in raw_stdout:gmatch("[^\r\n]+") do
    local refname, oid, created_at, subject = line:match("^([^\t]+)\t([^\t]+)\t([^\t]*)\t(.*)$")
    local id = refname and M.parse_ref(refname) or nil
    if id then
      local entry = by_id[id]
      if not entry then
        entry = {
          id = id,
          ref = refname,
          label = subject ~= "" and subject or id,
          created_at = created_at or "",
          repos = {},
          repo_count = 0,
        }
        by_id[id] = entry
      end
      if not entry.repos[repo_root] then
        entry.repos[repo_root] = oid
        entry.repo_count = entry.repo_count + 1
      end
    end
  end
end

--- Aggregate per-repo `for-each-ref` outputs into a sorted list (newest first).
---@param repo_outputs { repo_root: string, stdout: string }[]
---@return { id: string, ref: string, label: string, created_at: string, repos: table<string, string>, repo_count: integer }[]
function M.aggregate_snapshots(repo_outputs)
  local by_id = {}
  for _, item in ipairs(repo_outputs) do
    if item.stdout and item.stdout ~= "" then
      M.parse_for_each_ref(item.repo_root, item.stdout, by_id)
    end
  end

  local items = {}
  for _, entry in pairs(by_id) do
    items[#items + 1] = entry
  end

  table.sort(items, function(a, b)
    return a.id > b.id
  end)

  return items
end

--- Pure active base resolution logic.
---@param opts { selected_base?: string?, latest_refs?: { sym_target?: string?, sym_exists?: boolean, latest_exists?: boolean }[], snapshots?: { ref: string }[] }
---@return string
function M.resolve_active_base(opts)
  opts = opts or {}
  if opts.selected_base == "HEAD" then
    return "HEAD"
  end
  if opts.selected_base then
    return opts.selected_base
  end

  if opts.latest_refs then
    local best_sym = nil
    local has_latest = false
    for _, info in ipairs(opts.latest_refs) do
      if info.sym_target and info.sym_exists then
        local id = M.parse_ref(info.sym_target)
        if not best_sym then
          best_sym = { ref = info.sym_target, id = id }
        elseif id and (not best_sym.id or id > best_sym.id) then
          best_sym = { ref = info.sym_target, id = id }
        end
      elseif info.latest_exists then
        has_latest = true
      end
    end
    if best_sym then
      return best_sym.ref
    end
    if has_latest then
      return M.LATEST_REF
    end
  end

  if opts.snapshots and #opts.snapshots > 0 then
    return opts.snapshots[1].ref
  end

  return "HEAD"
end

--- Build human-friendly base info from a resolved base ref and optional snapshot list.
---@param ref string
---@param snapshots? { id: string, label: string }[]
---@return { ref: string, id: string, label: string }
function M.build_base_info(ref, snapshots)
  if ref == "HEAD" then
    return { ref = "HEAD", id = "HEAD", label = "HEAD" }
  end
  local id = M.parse_ref(ref)
  if id then
    if snapshots then
      for _, s in ipairs(snapshots) do
        if s.id == id then
          return { ref = ref, id = id, label = s.label }
        end
      end
    end
    return { ref = ref, id = id, label = id }
  end
  return { ref = ref, id = "latest", label = "latest" }
end

--- Resolve concrete `(base_ref, base_oid)` for a single repository given parsed OIDs.
---@param target_ref string
---@param target_oid? string
---@param head_oid? string
---@return string, string
function M.resolve_repo_base_ref(target_ref, target_oid, head_oid)
  if target_oid and target_oid ~= "" then
    return target_ref, target_oid
  end
  if target_ref ~= "HEAD" and head_oid and head_oid ~= "" then
    return "HEAD", head_oid
  end
  return M.EMPTY_TREE_OID, M.EMPTY_TREE_OID
end

return M
