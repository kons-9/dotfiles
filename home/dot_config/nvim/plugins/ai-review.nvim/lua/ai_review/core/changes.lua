-- Pure diff parsing, change item normalization, and reviewed content-hash state.
-- Strictly pure: no dependency on ui, editor, or integrations.

local M = {}

---@type table<string, string>
local reviewed_hashes = {}

--- Normalize path separators to forward slashes and strip trailing slash (except root/drive root).
---@param path string
---@return string
function M.normalize_path(path)
  if not path or path == "" then
    return ""
  end
  local normalized = path:gsub("\\", "/")
  if #normalized > 1 and not normalized:match("^%a:/$") then
    normalized = normalized:gsub("/+$", "")
  end
  return normalized
end

--- Split raw text bytes into lines (pure Lua equivalent of line splitting for buffer display).
---@param bytes? string
---@return string[]
function M.bytes_to_lines(bytes)
  if not bytes or bytes == "" then
    return {}
  end
  local normalized = bytes:gsub("\r\n", "\n")
  if normalized:sub(-1) == "\n" then
    normalized = normalized:sub(1, -2)
  end
  if normalized == "" then
    return { "" }
  end

  local lines = {}
  local pos = 1
  local len = #normalized
  while pos <= len + 1 do
    local nl = normalized:find("\n", pos, true)
    if not nl then
      lines[#lines + 1] = normalized:sub(pos)
      break
    end
    lines[#lines + 1] = normalized:sub(pos, nl - 1)
    pos = nl + 1
  end
  return lines
end

--- Parse `git diff-tree --name-status -z --no-renames` output.
---@param raw? string
---@return table<string, "A"|"M"|"D">, string[]
function M.parse_name_status_z(raw)
  local statuses = {}
  local order = {}
  if not raw or raw == "" then
    return statuses, order
  end

  local pos = 1
  local len = #raw
  while pos <= len do
    local nul1 = raw:find("\0", pos, true)
    if not nul1 then
      break
    end
    local code = raw:sub(pos, nul1 - 1)
    pos = nul1 + 1

    local nul2 = raw:find("\0", pos, true)
    if not nul2 then
      break
    end
    local path = raw:sub(pos, nul2 - 1)
    pos = nul2 + 1

    if path ~= "" then
      local ch = code:sub(1, 1)
      local norm_status = "M"
      if ch == "A" then
        norm_status = "A"
      elseif ch == "D" then
        norm_status = "D"
      end
      if not statuses[path] then
        order[#order + 1] = path
      end
      statuses[path] = norm_status
    end
  end

  return statuses, order
end

--- Parse `git diff-tree --numstat -z --no-renames` output.
---@param raw? string
---@return table<string, { added: integer, removed: integer }>
function M.parse_numstat_z(raw)
  local stats = {}
  if not raw or raw == "" then
    return stats
  end

  local pos = 1
  local len = #raw
  while pos <= len do
    local nul = raw:find("\0", pos, true)
    if not nul then
      break
    end
    local entry = raw:sub(pos, nul - 1)
    pos = nul + 1

    local add_str, rem_str, path = entry:match("^([^\t]+)\t([^\t]+)\t(.+)$")
    if path then
      stats[path] = {
        added = tonumber(add_str) or 0,
        removed = tonumber(rem_str) or 0,
      }
    end
  end

  return stats
end

--- Build a normalized change item.
---@param repo { name: string, root: string }
---@param rel_path string
---@param status "A"|"M"|"D"
---@param counts? { added?: integer, removed?: integer }
---@param base_ref? string
---@param reviewed? boolean
---@return { repo_name: string, repo_root: string, path: string, abs_path: string, status: "A"|"M"|"D", added: integer, removed: integer, reviewed: boolean, base?: string }
function M.normalize_change(repo, rel_path, status, counts, base_ref, reviewed)
  local norm_root = M.normalize_path(repo.root)
  local norm_rel = M.normalize_path(rel_path)
  return {
    repo_name = repo.name,
    repo_root = norm_root,
    path = norm_rel,
    abs_path = M.normalize_path(norm_root .. "/" .. norm_rel),
    status = status,
    added = (counts and counts.added) or 0,
    removed = (counts and counts.removed) or 0,
    reviewed = reviewed == true,
    base = base_ref,
  }
end

--- Parse and normalize all change items for a single repository.
---@param repo { name: string, root: string }
---@param name_status_raw? string
---@param numstat_raw? string
---@param base_ref? string
---@return table[]
function M.build_repo_changes(repo, name_status_raw, numstat_raw, base_ref)
  local statuses, order = M.parse_name_status_z(name_status_raw)
  local numstats = M.parse_numstat_z(numstat_raw)
  local items = {}
  for _, rel_path in ipairs(order) do
    items[#items + 1] = M.normalize_change(
      repo,
      rel_path,
      statuses[rel_path],
      numstats[rel_path],
      base_ref,
      false
    )
  end
  return items
end

--- Sort changes deterministically by repo_name then path.
---@param changes table[]
---@return table[]
function M.sort_changes(changes)
  table.sort(changes, function(a, b)
    if a.repo_name ~= b.repo_name then
      return a.repo_name < b.repo_name
    end
    return a.path < b.path
  end)
  return changes
end

--- Format a single-line human-readable summary of a change item.
---@param change table
---@return string
function M.format_change_line(change)
  return string.format(
    "%s %s +%d -%d [%s] %s",
    change.reviewed and "[x]" or "[ ]",
    change.status,
    change.added,
    change.removed,
    change.repo_name,
    change.path
  )
end

--- Stable state key for reviewed tracking (`repo_root + NUL + path`).
---@param change table
---@return string
function M.reviewed_key(change)
  return M.normalize_path(change.repo_root) .. "\0" .. change.path
end

--- Compute a content-hash token for a change given optional file bytes and a hash function.
---@param change table
---@param file_bytes? string
---@param hash_fn fun(input: string): string
---@return string
function M.make_content_hash(change, file_bytes, hash_fn)
  if file_bytes ~= nil then
    return "F:" .. hash_fn(file_bytes)
  end
  return "D:" .. hash_fn((change.base or "") .. "\0" .. change.path)
end

--- Check whether any reviewed hash is currently stored for a change item.
---@param change table
---@return boolean
function M.has_reviewed(change)
  return reviewed_hashes[M.reviewed_key(change)] ~= nil
end

--- Check whether a change is currently marked reviewed (auto-clearing if content hash changed).
---@param change table
---@param current_hash string
---@return boolean
function M.is_reviewed(change, current_hash)
  local key = M.reviewed_key(change)
  local saved = reviewed_hashes[key]
  if not saved then
    return false
  end
  if saved ~= current_hash then
    reviewed_hashes[key] = nil
    return false
  end
  return true
end

--- Toggle reviewed state for a change item against its current content hash.
---@param change table
---@param current_hash string
---@return boolean new_state
function M.toggle_reviewed(change, current_hash)
  local key = M.reviewed_key(change)
  local new_state
  if reviewed_hashes[key] == current_hash then
    reviewed_hashes[key] = nil
    new_state = false
  else
    reviewed_hashes[key] = current_hash
    new_state = true
  end
  change.reviewed = new_state
  return new_state
end

--- Remove reviewed marker for a single change.
---@param change table
function M.unmark_reviewed(change)
  reviewed_hashes[M.reviewed_key(change)] = nil
  change.reviewed = false
end

--- Clear all reviewed markers.
function M.clear_reviewed()
  reviewed_hashes = {}
end

return M
