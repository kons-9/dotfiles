local core_pr = require("pr_review.core.pr")

local M = {}

local DEFAULT_GH_CMD = "gh"

---@param gh_cmd? string
---@return boolean
function M.is_available(gh_cmd)
  return vim.fn.executable(gh_cmd or DEFAULT_GH_CMD) == 1
end

---@param text? string
---@return string
local function trim(text)
  if not text then
    return ""
  end
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

---@param args string[]
---@param opts? { cwd?: string, gh_cmd?: string, stdin?: string }
---@return string|nil stdout
---@return string|nil err
function M.run(args, opts)
  opts = opts or {}
  local gh_cmd = opts.gh_cmd or DEFAULT_GH_CMD

  if not M.is_available(gh_cmd) then
    return nil, string.format("gh CLI (%s) is not available in PATH", gh_cmd)
  end

  local cmd = { gh_cmd }
  for _, arg in ipairs(args) do
    table.insert(cmd, tostring(arg))
  end

  local sys_opts = {
    text = true,
  }
  if opts.cwd and opts.cwd ~= "" then
    sys_opts.cwd = opts.cwd
  end
  if opts.stdin ~= nil then
    sys_opts.stdin = opts.stdin
  end

  local ok, proc = pcall(vim.system, cmd, sys_opts)
  if not ok then
    return nil, string.format("failed to spawn %s: %s", gh_cmd, tostring(proc))
  end

  local result = proc:wait()
  if result.code ~= 0 then
    local detail = trim(result.stderr)
    if detail == "" then
      detail = trim(result.stdout)
    end
    if detail == "" then
      detail = string.format("exit code %d", result.code)
    end
    return nil, string.format("%s %s failed: %s", gh_cmd, table.concat(args, " "), detail)
  end

  return result.stdout or "", nil
end

---@param args string[]
---@param opts? { cwd?: string, gh_cmd?: string, stdin?: string }
---@return any|nil decoded
---@return string|nil err
function M.run_json(args, opts)
  local stdout, err = M.run(args, opts)
  if not stdout then
    return nil, err
  end

  local ok, decoded = pcall(vim.json.decode, stdout)
  if not ok then
    return nil, string.format("failed to decode gh JSON output: %s", tostring(decoded))
  end

  return decoded, nil
end

local VIEW_FIELDS = table.concat({
  "number",
  "title",
  "url",
  "baseRefName",
  "headRefName",
  "baseRefOid",
  "headRefOid",
}, ",")

---@param pr_ref? string|number
---@param opts? { cwd?: string, gh_cmd?: string }
---@return table|nil pr_info
---@return string|nil err
function M.view_pr(pr_ref, opts)
  local args = { "pr", "view" }
  if pr_ref ~= nil and tostring(pr_ref) ~= "" then
    table.insert(args, tostring(pr_ref))
  end
  table.insert(args, "--json")
  table.insert(args, VIEW_FIELDS)

  local data, err = M.run_json(args, opts)
  if not data then
    return nil, err
  end
  if type(data) ~= "table" or not data.number then
    return nil, "gh pr view returned unexpected payload"
  end
  return core_pr.normalize_pr(data)
end

local LIST_FIELDS = table.concat({
  "number",
  "title",
  "url",
  "author",
  "headRefName",
  "baseRefName",
}, ",")

---@param opts? { cwd?: string, gh_cmd?: string, state?: string, limit?: number }
---@return table[]|nil prs
---@return string|nil err
function M.list_prs(opts)
  opts = opts or {}
  local args = {
    "pr",
    "list",
    "--state",
    opts.state or "open",
    "--json",
    LIST_FIELDS,
  }
  if opts.limit then
    table.insert(args, "--limit")
    table.insert(args, tostring(opts.limit))
  end

  local data, err = M.run_json(args, opts)
  if not data then
    return nil, err
  end
  if type(data) ~= "table" then
    return nil, "gh pr list returned unexpected payload"
  end

  local normalized = {}
  for _, item in ipairs(data) do
    local pr = core_pr.normalize_pr(item)
    if pr then
      table.insert(normalized, pr)
    end
  end
  return normalized, nil
end

---@param pr_ref? string|number
---@param body string
---@param opts? { cwd?: string, gh_cmd?: string }
---@return boolean ok
---@return string|nil err
function M.comment(pr_ref, body, opts)
  if type(body) ~= "string" or trim(body) == "" then
    return false, "comment body must be a non-empty string"
  end

  local args = { "pr", "comment" }
  if pr_ref ~= nil and tostring(pr_ref) ~= "" then
    table.insert(args, tostring(pr_ref))
  end
  table.insert(args, "--body-file")
  table.insert(args, "-")

  local run_opts = vim.tbl_extend("force", opts or {}, { stdin = body })
  local _, err = M.run(args, run_opts)
  if err then
    return false, err
  end
  return true, nil
end

return M
