if vim.g.loaded_ai_review == 1 then
  return
end
vim.g.loaded_ai_review = 1

local function ai_review()
  local mod = require("ai_review")
  mod.ensure_autocmds()
  return mod
end

-- Register WorkspaceChanged / auto-refresh autocmds lazily on UIEnter or immediate setup
vim.api.nvim_create_autocmd("VimEnter", {
  once = true,
  callback = function()
    ai_review()
  end,
})

vim.api.nvim_create_user_command("AiReview", function()
  ai_review().open()
end, {
  desc = "Open AI Review changes picker",
})

vim.api.nvim_create_user_command("AiReviewSnapshot", function(opts)
  local label = (opts.args and opts.args ~= "") and opts.args or nil
  local snap = ai_review().create_snapshot(label)
  local ok_count = 0
  local fail_count = 0
  for _, res in pairs(snap.repos) do
    if res.ok then
      ok_count = ok_count + 1
    else
      fail_count = fail_count + 1
    end
  end
  if ok_count == 0 and fail_count == 0 then
    vim.notify("ai-review: No git repositories found for snapshot", vim.log.levels.WARN)
  elseif fail_count > 0 then
    vim.notify(
      string.format("ai-review: Snapshot %s created (%d ok, %d failed)", snap.id, ok_count, fail_count),
      vim.log.levels.WARN
    )
  else
    vim.notify(
      string.format("ai-review: Snapshot %s created across %d repo(s)", snap.id, ok_count),
      vim.log.levels.INFO
    )
  end
end, {
  nargs = "?",
  desc = "Create a multi-repo shadow snapshot",
})

vim.api.nvim_create_user_command("AiReviewSnapshots", function()
  ai_review().open_snapshots()
end, {
  desc = "Select AI Review comparison base snapshot",
})

vim.api.nvim_create_user_command("AiReviewBaseHead", function()
  ai_review().set_base("HEAD")
  vim.notify("ai-review: Base set to HEAD", vim.log.levels.INFO)
end, {
  desc = "Set AI Review comparison base to HEAD",
})

vim.api.nvim_create_user_command("AiReviewUndoFile", function()
  ai_review().undo_current_file()
end, {
  desc = "Undo changes in the current buffer back to active base",
})

vim.api.nvim_create_user_command("AiReviewUndoAll", function(opts)
  local ok, count, errs = ai_review().undo_all({ force = opts.bang })
  if errs and errs[1] == "cancelled" then
    return
  end
  if ok then
    vim.notify(string.format("ai-review: Restored %d file(s)", count), vim.log.levels.INFO)
  else
    vim.notify(
      string.format("ai-review: Restored %d file(s) with errors:\n%s", count, table.concat(errs, "\n")),
      vim.log.levels.ERROR
    )
  end
end, {
  bang = true,
  desc = "Undo all workspace changes back to active base (use ! to skip confirmation)",
})

vim.api.nvim_create_user_command("AiReviewToggleReviewed", function()
  ai_review().toggle_reviewed_current_file()
end, {
  desc = "Toggle reviewed state for the current buffer",
})
