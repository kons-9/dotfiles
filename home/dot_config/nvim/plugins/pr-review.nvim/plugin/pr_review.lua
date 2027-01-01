if vim.g.loaded_pr_review then
  return
end
vim.g.loaded_pr_review = 1

vim.api.nvim_create_user_command("PrReview", function(cmd_opts)
  local pr_ref = cmd_opts.args ~= "" and cmd_opts.args or nil
  require("pr_review").open(pr_ref)
end, {
  nargs = "?",
  desc = "Expand a pull request into a read-only worktree and open changed files",
})

vim.api.nvim_create_user_command("PrReviewList", function()
  require("pr_review").list()
end, {
  nargs = 0,
  desc = "List open pull requests across workspace repositories",
})

vim.api.nvim_create_user_command("PrReviewFiles", function()
  require("pr_review").files()
end, {
  nargs = 0,
  desc = "Open changed files picker for the active PR review session",
})

vim.api.nvim_create_user_command("PrReviewCleanup", function(cmd_opts)
  local wt_path = cmd_opts.args ~= "" and cmd_opts.args or nil
  require("pr_review").cleanup(wt_path)
end, {
  nargs = "?",
  desc = "Remove the active (or specified) PR review worktree",
})

vim.api.nvim_create_user_command("PrReviewToggleReadonly", function()
  require("pr_review").toggle_readonly()
end, {
  nargs = 0,
  desc = "Toggle read-only protection for the active PR review worktree",
})

vim.api.nvim_create_user_command("PrReviewComment", function(cmd_opts)
  local body = cmd_opts.args ~= "" and cmd_opts.args or nil
  require("pr_review").comment(body)
end, {
  nargs = "?",
  desc = "Post a comment to the active PR via gh pr comment",
})
