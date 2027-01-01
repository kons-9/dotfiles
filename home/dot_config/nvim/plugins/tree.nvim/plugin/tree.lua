if vim.g.loaded_tree_nvim then
  return
end
vim.g.loaded_tree_nvim = 1

vim.api.nvim_create_user_command("Tree", function(opts)
  local dir = opts.args ~= "" and opts.args or nil
  require("tree").open(dir)
end, {
  nargs = "?",
  complete = "dir",
  desc = "Open editable tree buffer",
})

vim.api.nvim_create_user_command("TreeToggle", function(opts)
  local dir = opts.args ~= "" and opts.args or nil
  require("tree").toggle(dir)
end, {
  nargs = "?",
  complete = "dir",
  desc = "Toggle editable tree buffer",
})
