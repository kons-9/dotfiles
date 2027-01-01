local core_pr = require("pr_review.core.pr")

local M = {}

---Split a NUL-delimited byte stream into tokens (ignoring trailing empty token).
---@param data string
---@return string[]
function M.split_nul(data)
  local tokens = {}
  if type(data) ~= "string" or data == "" then
    return tokens
  end
  local pos = 1
  local len = #data
  while pos <= len do
    local nul = data:find("\0", pos, true)
    if not nul then
      table.insert(tokens, data:sub(pos))
      break
    end
    table.insert(tokens, data:sub(pos, nul - 1))
    pos = nul + 1
  end
  return tokens
end

---Parse `git diff --numstat -z` output into a map keyed by file path.
---@param numstat_raw string
---@return table<string, { added: number, removed: number, binary: boolean }>
function M.parse_numstat(numstat_raw)
  local stats = {}
  local tokens = M.split_nul(numstat_raw)
  local idx = 1

  while idx <= #tokens do
    local tok = tokens[idx]
    local add_str, rem_str, rest = tok:match("^([^\t]+)\t([^\t]+)\t(.*)$")
    if add_str and rem_str then
      local binary = (add_str == "-" or rem_str == "-")
      local added = tonumber(add_str) or 0
      local removed = tonumber(rem_str) or 0
      local file_path = rest
      if rest == "" then
        -- Rename/copy format under --numstat -z: "<add>\t<rem>\t\0<old>\0<new>\0"
        local new_path = tokens[idx + 2]
        file_path = new_path or tokens[idx + 1] or ""
        idx = idx + 3
      else
        idx = idx + 1
      end
      if file_path ~= "" then
        stats[file_path] = {
          added = added,
          removed = removed,
          binary = binary,
        }
      end
    else
      idx = idx + 1
    end
  end

  return stats
end

---Parse `git diff --name-status -z` output into status entries (`M`/`A`/`D`/`R`/`C`...).
---@param status_raw string
---@return { status: string, path: string, old_path: string|nil }[]
function M.parse_name_status(status_raw)
  local entries = {}
  local tokens = M.split_nul(status_raw)
  local idx = 1

  while idx <= #tokens do
    local raw_status = tokens[idx]
    local code = raw_status:sub(1, 1)
    if code == "R" or code == "C" then
      local old_path = tokens[idx + 1]
      local new_path = tokens[idx + 2]
      idx = idx + 3
      if new_path and new_path ~= "" then
        table.insert(entries, {
          status = code,
          path = new_path,
          old_path = old_path,
        })
      end
    elseif code ~= "" then
      local file_path = tokens[idx + 1]
      idx = idx + 2
      if file_path and file_path ~= "" then
        table.insert(entries, {
          status = code,
          path = file_path,
          old_path = nil,
        })
      end
    else
      idx = idx + 1
    end
  end

  return entries
end

---Combine `git diff --name-status -z` and `--numstat -z` outputs into changed file entries.
---@param status_raw string
---@param numstat_raw string
---@param opts? { worktree_path?: string, base_ref?: string, head_ref?: string, repo_root?: string, resolve_abs_path?: fun(wt: string, rel: string): string }
---@return table[]
function M.parse_changed_files(status_raw, numstat_raw, opts)
  opts = opts or {}
  local stats = M.parse_numstat(numstat_raw)
  local status_entries = M.parse_name_status(status_raw)
  local files = {}

  for _, item in ipairs(status_entries) do
    local st = stats[item.path] or { added = 0, removed = 0, binary = false }
    local abs_path = nil
    if opts.worktree_path and opts.worktree_path ~= "" then
      if type(opts.resolve_abs_path) == "function" then
        abs_path = opts.resolve_abs_path(opts.worktree_path, item.path)
      else
        abs_path = core_pr.join_path(opts.worktree_path, item.path)
      end
    end

    table.insert(files, {
      path = item.path,
      old_path = item.old_path,
      abs_path = abs_path,
      status = item.status,
      added = st.added,
      removed = st.removed,
      binary = st.binary,
      base_ref = opts.base_ref,
      head_ref = opts.head_ref,
      repo_root = opts.repo_root,
      worktree_path = opts.worktree_path,
    })
  end

  return files
end

return M
