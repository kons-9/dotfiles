if vim.g.loaded_startup then
  return
end
vim.g.loaded_startup = 1

vim.api.nvim_create_user_command("Startup", function()
  require("startup").open()
end, {
  desc = "Open startup dashboard",
})
