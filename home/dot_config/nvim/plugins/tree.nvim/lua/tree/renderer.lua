-- Tree UI renderer, line parser, and live reformatter for tree.nvim.
-- Owns ALL box-drawing characters, indentation, expand/collapse markers,
-- and concealed /NNN ID prefixes.

local path_mod = require("tree.core.path")

local M = {}

local normalize_path = path_mod.normalize_path
local path_key = path_mod.path_key
local join_path = path_mod.join_path
local basename = path_mod.basename

local VERT = "│  "
local SPACE = "   "
local TEE = "├─ "
local ELBOW = "└─ "
local MARK_EXPANDED = "▾ "
local MARK_COLLAPSED = "▸ "

---@param roots ({ name?: string, path: string }|string)[]
---@return { name: string, path: string }[]
local function normalize_roots(roots)
  local out = {}
  for i = 1, #(roots or {}) do
    local r = roots[i]
    if type(r) == "string" then
      local p = normalize_path(r)
      out[#out + 1] = { name = basename(p), path = p }
    elseif type(r) == "table" and type(r.path) == "string" then
      local p = normalize_path(r.path)
      local name = (type(r.name) == "string" and r.name ~= "") and r.name or basename(p)
      out[#out + 1] = { name = name, path = p }
    end
  end
  return out
end

---@param expanded_set table<string, boolean>|nil
---@param path string
---@return boolean
local function is_expanded_in_set(expanded_set, path)
  if type(expanded_set) ~= "table" then
    return false
  end
  local norm = normalize_path(path)
  if expanded_set[norm] ~= nil then
    return not not expanded_set[norm]
  end
  local key = path_key(norm)
  if expanded_set[key] ~= nil then
    return not not expanded_set[key]
  end
  return false
end

---@param nodes table[]
---@param multi_root boolean
---@return string[], table
local function format_nodes(nodes, multi_root)
  local lines = {}
  local meta_lines = {}
  local by_id = {}
  local has_more = {}

  local n = #nodes
  local is_last_arr = {}
  local seen_at_depth = {}
  local max_seen_depth = 0
  for i = n, 1, -1 do
    local node = nodes[i]
    if node.is_root then
      seen_at_depth = {}
      max_seen_depth = 0
    else
      local d = node.depth
      is_last_arr[i] = not seen_at_depth[d]
      seen_at_depth[d] = true
      for deeper = d + 1, max_seen_depth do
        seen_at_depth[deeper] = nil
      end
      max_seen_depth = d
    end
  end

  for i = 1, n do
    local node = nodes[i]
    local line
    if node.is_root then
      has_more = {}
      if multi_root then
        local mark = node.is_expanded and MARK_EXPANDED or MARK_COLLAPSED
        line = mark .. node.name .. "/"
      else
        line = node.name .. "/"
      end
    else
      local d = node.depth
      local is_last = is_last_arr[i]
      has_more[d] = not is_last

      local parts = {}
      if node.id then
        parts[#parts + 1] = "/" .. node.id .. " "
      end
      for lvl = 1, d - 1 do
        parts[#parts + 1] = has_more[lvl] and VERT or SPACE
      end
      parts[#parts + 1] = is_last and ELBOW or TEE
      if node.is_dir then
        parts[#parts + 1] = node.is_expanded and MARK_EXPANDED or MARK_COLLAPSED
      end
      parts[#parts + 1] = node.name .. (node.is_dir and "/" or "")
      line = table.concat(parts)
    end

    lines[i] = line
    local m = {
      is_root = not not node.is_root,
      root_index = node.root_index,
      id = node.id,
      name = node.name,
      path = node.path,
      parent_path = node.parent_path,
      depth = node.depth,
      is_dir = not not node.is_dir,
      is_expanded = not not node.is_expanded,
      raw = line,
      name_col = #line - #node.name - (node.is_dir and 1 or 0),
      marker_width = node.is_dir and (not node.is_root or multi_root) and #MARK_EXPANDED or 0,
    }
    meta_lines[i] = m
    if m.id then
      local list = by_id[m.id]
      if not list then
        list = {}
        by_id[m.id] = list
      end
      list[#list + 1] = i
    end
  end

  return lines, { lines = meta_lines, by_id = by_id }
end

---Render roots and expanded directories into tree buffer lines, visible entries, and line_meta.
---@param roots ({ name?: string, path: string }|string)[]
---@param expanded_set table<string, boolean>|nil
---@param registry table TreeRegistry instance
---@param fs_list fun(dir: string): { name: string, path?: string, is_dir: boolean }[]
---@return { lines: string[], visible_entries: table[], line_meta: table }
function M.render(roots, expanded_set, registry, fs_list)
  local norm_roots = normalize_roots(roots)
  local multi_root = #norm_roots > 1
  local nodes = {}
  local visible_entries = {}

  local function walk_dir(dir_path, depth)
    local children = fs_list(dir_path) or {}
    for i = 1, #children do
      local child = children[i]
      local cpath = child.path and normalize_path(child.path) or join_path(dir_path, child.name)
      local reg = registry:register({
        path = cpath,
        parent_path = dir_path,
        name = child.name,
        is_dir = not not child.is_dir,
      })
      visible_entries[#visible_entries + 1] = {
        id = reg.id,
        path = reg.path,
        parent_path = reg.parent_path,
        name = reg.name,
        is_dir = reg.is_dir,
      }
      local expanded = reg.is_dir and is_expanded_in_set(expanded_set, reg.path)
      nodes[#nodes + 1] = {
        is_root = false,
        id = reg.id,
        name = reg.name,
        path = reg.path,
        parent_path = reg.parent_path,
        depth = depth,
        is_dir = reg.is_dir,
        is_expanded = expanded,
      }
      if expanded then
        walk_dir(reg.path, depth + 1)
      end
    end
  end

  for r_idx = 1, #norm_roots do
    local root = norm_roots[r_idx]
    local root_expanded = (not multi_root) or is_expanded_in_set(expanded_set, root.path)
    nodes[#nodes + 1] = {
      is_root = true,
      root_index = r_idx,
      id = nil,
      name = root.name,
      path = root.path,
      parent_path = nil,
      depth = 0,
      is_dir = true,
      is_expanded = root_expanded,
    }
    if root_expanded then
      walk_dir(root.path, 1)
    end
  end

  local lines, line_meta = format_nodes(nodes, multi_root)
  return {
    lines = lines,
    visible_entries = visible_entries,
    line_meta = line_meta,
  }
end

---Strip box-drawing prefix, optional /NNN ID, and triangle marker from a single line.
---@param line string
---@return table
local function parse_raw_line(line)
  local s = line or ""
  local id = nil
  local id_match, rest = s:match("^/(%d+)%s+(.*)$")
  if id_match then
    id = id_match
    s = rest
  end

  local indent = 0
  while true do
    if s:sub(1, #VERT) == VERT then
      indent = indent + 1
      s = s:sub(#VERT + 1)
    elseif s:sub(1, 3) == SPACE then
      indent = indent + 1
      s = s:sub(4)
    elseif s:sub(1, 3) == "│" then
      -- Tolerate "│" with slightly altered trailing spaces.
      indent = indent + 1
      s = s:sub(4):gsub("^ +", "", 1)
    else
      break
    end
  end

  local has_branch = false
  if s:sub(1, #TEE) == TEE then
    has_branch = true
    s = s:sub(#TEE + 1)
  elseif s:sub(1, #ELBOW) == ELBOW then
    has_branch = true
    s = s:sub(#ELBOW + 1)
  elseif s:sub(1, 6) == "├─" or s:sub(1, 6) == "└─" then
    has_branch = true
    s = s:sub(7):gsub("^%s*", "")
  end

  local marker = nil
  if s:sub(1, #MARK_EXPANDED) == MARK_EXPANDED then
    marker = "expanded"
    s = s:sub(#MARK_EXPANDED + 1)
  elseif s:sub(1, #MARK_COLLAPSED) == MARK_COLLAPSED then
    marker = "collapsed"
    s = s:sub(#MARK_COLLAPSED + 1)
  elseif s:sub(1, 3) == "▾" then
    marker = "expanded"
    s = s:sub(4):gsub("^%s*", "")
  elseif s:sub(1, 3) == "▸" then
    marker = "collapsed"
    s = s:sub(4):gsub("^%s*", "")
  end

  local trimmed = s:gsub("^%s+", ""):gsub("%s+$", "")
  local has_slash = trimmed:sub(-1) == "/"
  local name = trimmed:gsub("/+$", "")
  local is_dir = has_slash or (marker ~= nil)

  return {
    id = id,
    has_branch = has_branch,
    raw_depth = has_branch and (indent + 1) or 0,
    marker = marker,
    name = name,
    is_dir = is_dir,
    is_empty = (name == ""),
  }
end

---Compute LCS match indices on `new_items` against `old_lines` to identify
---unmoved structural lines vs newly inserted / pasted / moved lines.
---@param old_lines table[]|nil
---@param new_items table[]
---@return table<integer, boolean> matched_new_indices
local function compute_unmoved_matches(old_lines, new_items)
  if type(old_lines) ~= "table" or #old_lines == 0 or #new_items == 0 then
    return {}
  end

  local old_keys = {}
  for i = 1, #old_lines do
    local ol = old_lines[i]
    if ol.is_root then
      old_keys[i] = "__ROOT_" .. tostring(ol.root_index or 1) .. "__"
    elseif ol.id then
      old_keys[i] = "id:" .. ol.id
    else
      old_keys[i] = ""
    end
  end

  local new_keys = {}
  for j = 1, #new_items do
    local ni = new_items[j]
    if ni.pasted then
      -- A put can land at the exact same row after dd; don't match it as unmoved.
      new_keys[j] = ""
    elseif ni.is_root then
      new_keys[j] = "__ROOT_" .. tostring(ni.root_index or 1) .. "__"
    elseif ni.id then
      new_keys[j] = "id:" .. ni.id
    else
      new_keys[j] = ""
    end
  end

  local n = #old_keys
  local m = #new_keys

  local matched = {}

  -- Trim matching leading keys in O(min(n, m)).
  local lo = 1
  while lo <= n and lo <= m do
    local ok = old_keys[lo]
    if ok ~= "" and ok == new_keys[lo] then
      matched[lo] = true
      lo = lo + 1
    else
      break
    end
  end

  -- Trim matching trailing keys in O(min(n, m)).
  local old_hi = n
  local new_hi = m
  while old_hi >= lo and new_hi >= lo do
    local ok = old_keys[old_hi]
    if ok ~= "" and ok == new_keys[new_hi] then
      matched[new_hi] = true
      old_hi = old_hi - 1
      new_hi = new_hi - 1
    else
      break
    end
  end

  local sub_n = old_hi - lo + 1
  local sub_m = new_hi - lo + 1
  if sub_n <= 0 or sub_m <= 0 then
    return matched
  end

  -- For very large remaining slices, fall back to greedy monotonic matching to stay O(N + M).
  if sub_n * sub_m > 400000 then
    local old_pos = {}
    for i = lo, old_hi do
      if old_keys[i] ~= "" and not old_pos[old_keys[i]] then
        old_pos[old_keys[i]] = i
      end
    end
    local last_old = lo - 1
    for j = lo, new_hi do
      local k = new_keys[j]
      local p = k ~= "" and old_pos[k] or nil
      if p and p > last_old then
        matched[j] = true
        last_old = p
      end
    end
    return matched
  end

  -- Standard LCS DP on the trimmed middle slice old_keys[lo..old_hi] vs new_keys[lo..new_hi].
  -- dp[i][j] = LCS length of old[lo+i-1..old_hi] and new[lo+j-1..new_hi]
  -- (suffix DP so forward reconstruction prefers earlier matches for duplicates).
  local dp = {}
  for i = 1, sub_n + 1 do
    dp[i] = {}
    dp[i][sub_m + 1] = 0
  end
  for j = 1, sub_m do
    dp[sub_n + 1][j] = 0
  end

  local off = lo - 1
  for i = sub_n, 1, -1 do
    local ok = old_keys[off + i]
    for j = sub_m, 1, -1 do
      local nk = new_keys[off + j]
      if ok ~= "" and ok == nk then
        dp[i][j] = dp[i + 1][j + 1] + 1
      else
        local a = dp[i + 1][j]
        local b = dp[i][j + 1]
        dp[i][j] = a >= b and a or b
      end
    end
  end

  local i, j = 1, 1
  while i <= sub_n and j <= sub_m do
    local ok = old_keys[off + i]
    local nk = new_keys[off + j]
    if ok ~= "" and ok == nk and dp[i][j] == dp[i + 1][j + 1] + 1 then
      matched[off + j] = true
      i = i + 1
      j = j + 1
    elseif dp[i + 1][j] >= dp[i][j + 1] then
      i = i + 1
    else
      j = j + 1
    end
  end

  return matched
end

---Resolve lines into structured nodes using previous-line placement for pasted/new lines
---and preserving structural ancestor depth for unmoved lines.
---@param lines string[]
---@param roots ({ name?: string, path: string }|string)[]
---@param line_meta? table
---@param pasted? { first: integer, last: integer } 1-based linewise put range
---@return table[], boolean multi_root
local function resolve_lines(lines, roots, line_meta, pasted)
  local norm_roots = normalize_roots(roots)
  local multi_root = #norm_roots > 1
  local raw_items = {}
  local next_root_idx = 1

  for idx = 1, #(lines or {}) do
    local item = parse_raw_line(lines[idx])
    if not item.is_empty then
      item.pasted = pasted ~= nil and idx >= pasted.first and idx <= pasted.last
      -- Recognize root header lines (no ID, no box-drawing prefix, matching an unmatched root).
      if not item.pasted and item.id == nil and not item.has_branch and next_root_idx <= #norm_roots then
        for r = next_root_idx, #norm_roots do
          if item.name == norm_roots[r].name then
            item.is_root = true
            item.root_index = r
            item.root_path = norm_roots[r].path
            item.is_expanded = (not multi_root) or (item.marker ~= "collapsed")
            next_root_idx = r + 1
            break
          end
        end
      end
      raw_items[#raw_items + 1] = item
    end
  end

  local has_meta = type(line_meta) == "table" and type(line_meta.lines) == "table" and #line_meta.lines > 0
  local matched = has_meta and compute_unmoved_matches(line_meta.lines, raw_items) or nil

  local nodes = {}
  local stack = {}
  local prev = nil

  -- Fallback root if the user deleted the root header line.
  local default_root = norm_roots[1]
  if default_root then
    stack[0] = {
      is_root = true,
      root_index = 1,
      id = nil,
      name = default_root.name,
      path = default_root.path,
      parent_path = nil,
      depth = 0,
      is_dir = true,
      is_expanded = true,
    }
    prev = stack[0]
  end

  for i = 1, #raw_items do
    local item = raw_items[i]
    if item.is_root then
      local root_node = {
        is_root = true,
        root_index = item.root_index,
        id = nil,
        name = item.name,
        path = item.root_path,
        parent_path = nil,
        depth = 0,
        is_dir = true,
        is_expanded = item.is_expanded,
      }
      nodes[#nodes + 1] = root_node
      stack = { [0] = root_node }
      prev = root_node
    else
      -- Previous-line placement rule:
      --   - Expanded directory (▾ dir/) or root header -> child (depth = prev.depth + 1, parent = prev.path)
      --   - Collapsed directory (▸ dir/)               -> sibling (depth = prev.depth, parent = prev.parent_path)
      --   - File                                       -> sibling (depth = prev.depth, parent = prev.parent_path)
      local rule_depth, rule_parent
      if not prev then
        rule_depth = 1
        rule_parent = ""
      elseif prev.is_root or (prev.is_dir and prev.is_expanded) then
        rule_depth = prev.depth + 1
        rule_parent = prev.path
      else
        rule_depth = math.max(1, prev.depth)
        rule_parent = prev.parent_path
      end

      local is_pasted_or_new = item.pasted
        or (item.id == nil)
        or (not item.has_branch)
        or (item.raw_depth == 0)
        or (has_meta and not matched[i])

      local depth, parent_path
      if is_pasted_or_new or item.raw_depth > rule_depth then
        -- Strictly follow the previous-line placement rule, ignoring old indentation/box-drawing.
        depth = rule_depth
        parent_path = rule_parent
      else
        -- Unmoved structural line closing back to an ancestor directory.
        local ancestor = stack[item.raw_depth - 1]
        if ancestor and (ancestor.is_root or ancestor.is_expanded) then
          depth = item.raw_depth
          parent_path = ancestor.path
        else
          depth = rule_depth
          parent_path = rule_parent
        end
      end

      local full_path = join_path(parent_path, item.name)
      local is_expanded = item.is_dir and (item.marker == "expanded")

      local node = {
        is_root = false,
        id = item.id,
        name = item.name,
        path = full_path,
        parent_path = parent_path,
        depth = depth,
        is_dir = item.is_dir,
        is_expanded = is_expanded,
      }
      nodes[#nodes + 1] = node

      -- Trim deeper stack entries and push if expanded dir.
      for k = depth, #stack do
        stack[k] = nil
      end
      if node.is_dir and node.is_expanded then
        stack[depth] = node
      end
      prev = node
    end
  end

  return nodes, multi_root
end

---Parse edited tree buffer lines into planner `after_entries`.
---@param lines string[]
---@param roots ({ name?: string, path: string }|string)[]
---@param line_meta? table
---@return { id: string|nil, parent_path: string, name: string, is_dir: boolean }[]
function M.parse(lines, roots, line_meta)
  local nodes = resolve_lines(lines, roots, line_meta)
  local entries = {}
  for i = 1, #nodes do
    local n = nodes[i]
    if not n.is_root then
      entries[#entries + 1] = {
        id = n.id,
        parent_path = n.parent_path,
        name = n.name,
        is_dir = n.is_dir,
      }
    end
  end
  return entries
end

---Reformat edited lines so box-drawing characters and indentation cleanly snap
---to the resolved parent hierarchy.
---@param lines string[]
---@param roots ({ name?: string, path: string }|string)[]
---@param line_meta? table
---@param pasted? { first: integer, last: integer }
---@return string[], table new_line_meta
function M.reformat_lines(lines, roots, line_meta, pasted)
  local nodes, multi_root = resolve_lines(lines, roots, line_meta, pasted)
  return format_nodes(nodes, multi_root)
end

return M
