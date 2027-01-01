if vim.g.loaded_wezterm_notify_nvim then
  return
end
vim.g.loaded_wezterm_notify_nvim = 1

vim.api.nvim_create_user_command("WezTermNotify", function(opts)
  require("wezterm_notify").show(opts.args)
end, { nargs = "+", desc = "Show a WezTerm notification" })
