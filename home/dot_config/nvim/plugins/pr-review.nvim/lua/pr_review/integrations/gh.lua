local core_pr = require("pr_review.core.pr")

local M = {}

local DEFAULT_GH_CMD = "gh"
local default_gh_executable = vim.fn.executable(DEFAULT_GH_CMD) == 1
local executable_cache = {
  [DEFAULT_GH_CMD] = default_gh_executable,
}

---@param gh_cmd? string
---@return boolean
function M.is_available(gh_cmd)
  local cmd = gh_cmd or DEFAULT_GH_CMD
  local cached = executable_cache[cmd]
  if cached ~= nil then
    return cached
  end
  local ok = vim.fn.executable(cmd) == 1
  executable_cache[cmd] = ok
  return ok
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

---List pull requests asynchronously for a repository using `vim.system`.
---@param repo_root string
---@param opts? { cwd?: string, gh_cmd?: string, state?: string, limit?: number }
---@param cb fun(prs?: table[], err?: string)
function M.list_prs_async(repo_root, opts, cb)
  opts = opts or {}
  local gh_cmd = opts.gh_cmd or DEFAULT_GH_CMD
  if not M.is_available(gh_cmd) then
    vim.schedule(function()
      cb(nil, string.format("gh CLI (%s) is not available in PATH", gh_cmd))
    end)
    return
  end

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

  local cmd = { gh_cmd }
  for _, arg in ipairs(args) do
    table.insert(cmd, tostring(arg))
  end

  local sys_opts = { text = true }
  local cwd = (repo_root and repo_root ~= "") and repo_root or opts.cwd
  if cwd and cwd ~= "" then
    sys_opts.cwd = cwd
  end

  local ok, proc = pcall(
    vim.system,
    cmd,
    sys_opts,
    vim.schedule_wrap(function(result)
      if not result or result.code ~= 0 then
        local detail = trim(result and result.stderr)
        if detail == "" then
          detail = trim(result and result.stdout)
        end
        if detail == "" then
          detail = string.format("exit code %d", (result and result.code) or -1)
        end
        cb(nil, string.format("%s %s failed: %s", gh_cmd, table.concat(args, " "), detail))
        return
      end

      local dec_ok, decoded = pcall(vim.json.decode, result.stdout or "")
      if not dec_ok then
        cb(nil, string.format("failed to decode gh JSON output: %s", tostring(decoded)))
        return
      end
      if type(decoded) ~= "table" then
        cb(nil, "gh pr list returned unexpected payload")
        return
      end

      local normalized = {}
      for _, item in ipairs(decoded) do
        local pr = core_pr.normalize_pr(item)
        if pr then
          table.insert(normalized, pr)
        end
      end
      cb(normalized, nil)
    end)
  )

  if not ok then
    vim.schedule(function()
      cb(nil, string.format("failed to spawn %s: %s", gh_cmd, tostring(proc)))
    end)
  end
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
