-- Picker UI orchestration (uses integrations.snacks when available, else vim.ui.select;
-- handles confirmation prompts and user notifications).

local core_changes = require("ai_review.core.changes")
local snacks = require("ai_review.integrations.snacks")

local M = {}

--- Prompt user for Yes/No confirmation unless `opts.force == true`.
---@param prompt string
---@param opts? { force?: boolean }
---@return boolean
function M.confirm(prompt, opts)
  if opts and opts.force == true then
    return true
  end
  local choice = vim.fn.confirm(prompt, "&Yes\n&No", 2)
  return choice == 1
end

---@param changes table[]
---@return table[]
local function build_change_items(changes)
  local items = {}
  for _, change in ipairs(changes) do
    items[#items + 1] = {
      text = core_changes.format_change_line(change),
      file = change.abs_path,
      change = change,
    }
  end
  return items
end

--- Open the changes picker (Snacks.picker if available, else vim.ui.select fallback).
---@param opts? { repos?: table[], base?: string, picker_keys?: table }
---@param handlers { get_changes: fun(opts?: table): table[], get_base_info: fun(opts?: table): table, get_unified_diff: fun(change: table): string[], get_unified_diff_async?: fun(change: table, cb: fun(lines: string[])), open_diff: fun(change: table), undo_file: fun(change: table): (boolean, string?), toggle_reviewed: fun(change: table): boolean }
function M.open(opts, handlers)
  opts = opts or {}
  local base_info = handlers.get_base_info({ repos = opts.repos, base = opts.base })
  local title = string.format("AI Review (%s)", base_info.label)
  local changes_opts = vim.tbl_extend("keep", { base = base_info.ref }, opts)

  if snacks.is_available() then
    snacks.open_changes({
      title = title,
      picker_keys = opts.picker_keys,
      get_items = function()
        return build_change_items(handlers.get_changes(changes_opts))
      end,
      format_change_line = core_changes.format_change_line,
      get_preview_lines = function(change)
        return handlers.get_unified_diff(change)
      end,
      get_unified_diff_async = handlers.get_unified_diff_async,
      on_confirm = function(change)
        handlers.open_diff(change)
      end,
      on_undo = function(change)
        local prompt = string.format("Undo [%s] %s?", change.repo_name, change.path)
        if not M.confirm(prompt) then
          return false
        end
        local ok, err = handlers.undo_file(change)
        if ok then
          vim.notify(
            string.format("ai-review: Undid [%s] %s", change.repo_name, change.path),
            vim.log.levels.INFO
          )
        else
          vim.notify("ai-review: Undo failed: " .. tostring(err), vim.log.levels.ERROR)
        end
        return true
      end,
      on_toggle_reviewed = function(change)
        return handlers.toggle_reviewed(change)
      end,
    })
    return
  end

  local changes = handlers.get_changes(changes_opts)
  if #changes == 0 then
    vim.notify("ai-review: No changes against " .. base_info.label, vim.log.levels.INFO)
    return
  end

  vim.ui.select(changes, {
    prompt = title .. ":",
    format_item = function(change)
      return core_changes.format_change_line(change)
    end,
  }, function(choice)
    if choice then
      handlers.open_diff(choice)
    end
  end)
end

---@param entry table
---@return string
local function format_snapshot_entry(entry)
  local mark = entry.is_current and "*" or " "
  if entry.id == "HEAD" then
    return string.format("%s HEAD  %s", mark, entry.label)
  end
  return string.format(
    "%s %s  %s  (%d repo%s)",
    mark,
    entry.id,
    entry.label,
    entry.repo_count,
    entry.repo_count == 1 and "" or "s"
  )
end

--- Open a picker to choose the comparison base (snapshots or HEAD).
---@param opts? { repos?: table[] }
---@param handlers { list_snapshots: fun(opts?: table): table[], get_base: fun(opts?: table): string, set_base: fun(id: string) }
function M.open_snapshots(opts, handlers)
  opts = opts or {}
  local snaps = handlers.list_snapshots(opts)
  local current_base = handlers.get_base(opts)

  local entries = {
    {
      id = "HEAD",
      ref = "HEAD",
      label = "HEAD (current git commit)",
      created_at = "",
      repo_count = 0,
      is_current = current_base == "HEAD",
    },
  }

  for _, s in ipairs(snaps) do
    entries[#entries + 1] = {
      id = s.id,
      ref = s.ref,
      label = s.label,
      created_at = s.created_at,
      repo_count = s.repo_count,
      is_current = current_base == s.ref,
    }
  end

  local function apply_choice(entry)
    handlers.set_base(entry.id)
    vim.notify("ai-review: Base set to " .. entry.id, vim.log.levels.INFO)
  end

  if snacks.is_available() then
    snacks.open_snapshots({
      title = "AI Review Base Snapshot",
      entries = entries,
      format_entry = format_snapshot_entry,
      on_confirm = apply_choice,
    })
    return
  end

  vim.ui.select(entries, {
    prompt = "Select AI Review base:",
    format_item = format_snapshot_entry,
  }, function(choice)
    if choice then
      apply_choice(choice)
    end
  end)
end

return M
