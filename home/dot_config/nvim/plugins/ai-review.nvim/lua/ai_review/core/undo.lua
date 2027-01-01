-- Pure undo plan calculation (which files to unlink vs restore from base).
-- Strictly pure: no dependency on ui, editor, or integrations.

local M = {}

---@class AiReviewUndoStep
---@field action "unlink"|"restore"
---@field change table
---@field repo_root string
---@field path string
---@field abs_path string
---@field base? string

--- Calculate the undo step for a single change item.
---@param change table
---@return AiReviewUndoStep?, string?
function M.plan_file(change)
  if type(change) ~= "table" or not change.abs_path or not change.repo_root or not change.path then
    return nil, "invalid change item"
  end

  if change.status == "A" then
    return {
      action = "unlink",
      change = change,
      repo_root = change.repo_root,
      path = change.path,
      abs_path = change.abs_path,
      base = change.base,
    }, nil
  end

  if change.status == "M" or change.status == "D" then
    return {
      action = "restore",
      change = change,
      repo_root = change.repo_root,
      path = change.path,
      abs_path = change.abs_path,
      base = change.base,
    }, nil
  end

  return nil, "unsupported change status: " .. tostring(change.status)
end

--- Calculate an ordered undo plan for a list of changes.
---@param changes table[]
---@return { steps: AiReviewUndoStep[], invalid: { change: table, err: string }[], unlink_count: integer, restore_count: integer }
function M.plan_changes(changes)
  local steps = {}
  local invalid = {}
  local unlink_count = 0
  local restore_count = 0

  for _, change in ipairs(changes or {}) do
    local step, err = M.plan_file(change)
    if step then
      steps[#steps + 1] = step
      if step.action == "unlink" then
        unlink_count = unlink_count + 1
      else
        restore_count = restore_count + 1
      end
    else
      invalid[#invalid + 1] = {
        change = change,
        err = err or "unknown error",
      }
    end
  end

  return {
    steps = steps,
    invalid = invalid,
    unlink_count = unlink_count,
    restore_count = restore_count,
  }
end

return M
