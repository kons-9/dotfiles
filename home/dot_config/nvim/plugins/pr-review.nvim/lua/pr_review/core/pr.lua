local M = {}

local IS_WINDOWS = package.config:sub(1, 1) == "\\"

---@param text any
---@return string|nil
local function non_empty_string(text)
  if type(text) == "string" and text ~= "" then
    return text
  end
  return nil
end

---@param path string
---@return string
function M.clean_path(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end

  local cleaned = path:gsub("\\", "/")
  local unc_prefix = cleaned:sub(1, 2) == "//"
  cleaned = cleaned:gsub("/+", "/")
  if unc_prefix then
    cleaned = "/" .. cleaned
  end

  if cleaned == "/" then
    return cleaned
  end
  if IS_WINDOWS and cleaned:match("^%a:/$") then
    return cleaned
  end
  return (cleaned:gsub("/+$", ""))
end

---@param ... string
---@return string
function M.join_path(...)
  local parts = {}
  for i = 1, select("#", ...) do
    local seg = select(i, ...)
    if type(seg) == "string" and seg ~= "" then
      table.insert(parts, seg)
    end
  end
  if #parts == 0 then
    return ""
  end
  return M.clean_path(table.concat(parts, "/"))
end

---@param path string
---@return string
function M.basename(path)
  local cleaned = M.clean_path(path)
  if cleaned == "" or cleaned == "/" then
    return cleaned
  end
  return cleaned:match("([^/]+)$") or cleaned
end

---@param name any
---@return string
function M.sanitize_segment(name)
  local cleaned = tostring(name or ""):gsub("[^%w%._%-]", "_"):gsub("^_+", ""):gsub("_+$", "")
  if cleaned == "" then
    return "repo"
  end
  return cleaned
end

---@param repo_root string
---@return string
function M.repo_name(repo_root)
  return M.sanitize_segment(M.basename(repo_root))
end

---@param path string
---@return string
function M.path_key(path)
  local norm = M.clean_path(path)
  if IS_WINDOWS then
    return norm:lower()
  end
  return norm
end

---@param file_path string
---@param dir_path string
---@return boolean
function M.path_in_dir(file_path, dir_path)
  if type(file_path) ~= "string" or file_path == "" or type(dir_path) ~= "string" or dir_path == "" then
    return false
  end
  local fk = M.path_key(file_path)
  local dk = M.path_key(dir_path)
  if fk == dk then
    return true
  end
  local prefix = dk:sub(-1) == "/" and dk or (dk .. "/")
  return fk:sub(1, #prefix) == prefix
end

---@param author any
---@return string
function M.author_login(author)
  if type(author) == "table" and type(author.login) == "string" then
    return author.login
  end
  if type(author) == "string" then
    return author
  end
  return ""
end

---Normalize raw PR metadata into a consistent table without mutating input.
---@param raw table
---@return table|nil pr
---@return string|nil err
function M.normalize_pr(raw)
  if type(raw) ~= "table" then
    return nil, "pr_info must be a table"
  end

  local num = raw.number
  if type(num) == "string" then
    num = tonumber(num) or num
  end

  local normalized = {
    number = num,
    title = type(raw.title) == "string" and raw.title or "",
    url = type(raw.url) == "string" and raw.url or "",
    author = raw.author,
    baseRefName = non_empty_string(raw.baseRefName),
    headRefName = non_empty_string(raw.headRefName),
    baseRefOid = non_empty_string(raw.baseRefOid),
    headRefOid = non_empty_string(raw.headRefOid),
    base_ref = non_empty_string(raw.base_ref),
    head_ref = non_empty_string(raw.head_ref),
    commit = non_empty_string(raw.commit),
    repo_root = non_empty_string(raw.repo_root),
    repo_name = non_empty_string(raw.repo_name),
  }
  return normalized, nil
end

---Build a dense, deduplicated list of candidate git refs for resolving a PR's base commit.
---@param pr_info table
---@param remote? string
---@return string[]
function M.base_candidates(pr_info, remote)
  local candidates = {}
  local seen = {}
  local remote_name = non_empty_string(remote) or "origin"

  local function push(ref)
    if type(ref) == "string" and ref ~= "" and not seen[ref] then
      seen[ref] = true
      table.insert(candidates, ref)
    end
  end

  if type(pr_info) ~= "table" then
    return candidates
  end

  push(pr_info.baseRefOid)
  push(pr_info.base_ref)
  if type(pr_info.baseRefName) == "string" and pr_info.baseRefName ~= "" then
    push(remote_name .. "/" .. pr_info.baseRefName)
    push(pr_info.baseRefName)
  end

  return candidates
end

---@param pr_info table
---@param fallback_oid? string
---@return string
function M.pr_id(pr_info, fallback_oid)
  if type(pr_info) == "table" then
    if pr_info.number ~= nil and tostring(pr_info.number) ~= "" then
      return tostring(pr_info.number)
    end
    if non_empty_string(pr_info.headRefName) then
      return pr_info.headRefName
    end
    if non_empty_string(pr_info.head_ref) then
      return pr_info.head_ref
    end
  end
  if non_empty_string(fallback_oid) then
    return fallback_oid:sub(1, 8)
  end
  return "pr"
end

---Compute the detached worktree path for a repository and PR identifier.
---@param repo_root string
---@param pr_id string|number
---@param worktree_root string
---@return string
function M.worktree_path(repo_root, pr_id, worktree_root)
  local dir_name = "pr-" .. M.sanitize_segment(tostring(pr_id))
  return M.join_path(worktree_root, M.repo_name(repo_root), dir_name)
end

-- Active PR review session state.
local state = {
  active_worktrees = {},
  current = nil,
}

---@param fields table
---@return table
function M.new_session(fields)
  return {
    repo_root = fields.repo_root,
    repo_name = fields.repo_name,
    worktree_path = fields.worktree_path,
    pr = fields.pr,
    base_ref = fields.base_ref,
    head_ref = fields.head_ref,
    files = fields.files or {},
    readonly = fields.readonly ~= false,
    reused = fields.reused == true,
  }
end

---@param session table
---@return table
function M.set_session(session)
  local wt_key = M.path_key(session.worktree_path)
  state.active_worktrees[wt_key] = session
  state.current = session
  return session
end

---@return table|nil
function M.get_current()
  return state.current
end

---@return table<string, table>
function M.get_active_worktrees()
  return state.active_worktrees
end

---@param wt_path string
---@return table|nil
function M.get_session(wt_path)
  if type(wt_path) ~= "string" or wt_path == "" then
    return nil
  end
  return state.active_worktrees[M.path_key(wt_path)]
end

---@param path string
---@return table|nil
function M.find_session_for_path(path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  for _, session in pairs(state.active_worktrees) do
    if M.path_in_dir(path, session.worktree_path) then
      return session
    end
  end
  return nil
end

---@param wt_path? string
---@return string|nil target_path
---@return table|nil session
function M.resolve_cleanup_target(wt_path)
  if type(wt_path) == "string" and wt_path ~= "" then
    local cleaned = M.clean_path(wt_path)
    return cleaned, state.active_worktrees[M.path_key(cleaned)]
  end
  if state.current then
    return state.current.worktree_path, state.current
  end
  for _, session in pairs(state.active_worktrees) do
    return session.worktree_path, session
  end
  return nil, nil
end

---@param wt_path string
function M.remove_session(wt_path)
  local key = M.path_key(wt_path)
  state.active_worktrees[key] = nil
  if state.current and M.path_key(state.current.worktree_path) == key then
    state.current = nil
    for _, remaining in pairs(state.active_worktrees) do
      state.current = remaining
      break
    end
  end
end

---@param session table
---@return boolean
function M.toggle_readonly(session)
  session.readonly = not session.readonly
  return session.readonly
end

function M.reset_state()
  state.active_worktrees = {}
  state.current = nil
end

return M
