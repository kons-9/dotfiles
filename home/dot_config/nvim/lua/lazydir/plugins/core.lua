local spec = {
  {
    "folke/lazy.nvim",
    version = "*",
  },
  {
    dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "os-wrapper.nvim"),
    name = "os-wrapper.nvim",
    lazy = false,
    priority = 1000,
    opts = {},
  },
}

return spec
