local core_pr = require("pr_review.core.pr")
local snacks = require("pr_review.integrations.snacks")

local M = {}

---@param entry table
---@return string
function M.format_file_entry(entry)
  local status = entry.status or "M"
  local display_path = entry.path or ""
  if entry.old_path and entry.old_path ~= "" and entry.old_path ~= display_path then
    display_path = string.format("%s -> %s", entry.old_path, display_path)
  end

  local stat_str
  if entry.binary then
    stat_str = "[binary]"
  else
    stat_str = string.format("+%d -%d", entry.added or 0, entry.removed or 0)
  end

  return string.format("[%s] %s (%s)", status, display_path, stat_str)
end

---@param pr table
---@return string
function M.format_pr_entry(pr)
  local author_login = core_pr.author_login(pr.author)
  local author = author_login ~= "" and (" @" .. author_login) or ""

  local repo_prefix = pr.repo_name and ("[" .. pr.repo_name .. "] ") or ""
  local branches = ""
  if pr.headRefName and pr.baseRefName then
    branches = string.format(" (%s -> %s)", pr.headRefName, pr.baseRefName)
  end

  return string.format("%s#%s %s%s%s", repo_prefix, tostring(pr.number or "?"), pr.title or "", author, branches)
end

---@param files table[]
---@param opts? { title?: string, picker?: "auto"|"snacks"|"select" }
---@param on_select? fun(entry: table)
function M.pick_files(files, opts, on_select)
  opts = opts or {}
  local title = opts.title or "PR Changed Files"
  local mode = opts.picker or "auto"

  if not files or #files == 0 then
    vim.notify("No changed files in this PR.", vim.log.levels.INFO)
    return
  end

  if mode ~= "select" then
    local handled = snacks.pick_files(files, {
      title = title,
      format_item = M.format_file_entry,
    }, on_select)
    if handled then
      return
    end
  end

  vim.ui.select(files, {
    prompt = title,
    format_item = M.format_file_entry,
  }, function(choice)
    if choice and on_select then
      on_select(choice)
    end
  end)
end

---@param prs table[]
---@param opts? { title?: string, picker?: "auto"|"snacks"|"select" }
---@param on_select? fun(pr: table)
function M.pick_prs(prs, opts, on_select)
  opts = opts or {}
  local title = opts.title or "Open Pull Requests"
  local mode = opts.picker or "auto"

  if not prs or #prs == 0 then
    vim.notify("No open pull requests found.", vim.log.levels.INFO)
    return
  end

  if mode ~= "select" then
    local handled = snacks.pick_prs(prs, {
      title = title,
      format_item = M.format_pr_entry,
    }, on_select)
    if handled then
      return
    end
  end

  vim.ui.select(prs, {
    prompt = title,
    format_item = M.format_pr_entry,
  }, function(choice)
    if choice and on_select then
      on_select(choice)
    end
  end)
end

return M
