local spec = {
  {
    "rmagatti/auto-session",
    cmd = "AutoSession",
    keys = {
      { "<leader>ss", "<cmd>AutoSession save<CR>", desc = "Save Session" },
      { "<leader>sr", "<cmd>AutoSession restore<CR>", desc = "Restore Session" },
    },
    config = function()
      local dir = (os.getenv("XDG_CACHE_HOME") or vim.fn.stdpath("cache")) .. "/nvim_sessions/"
      require("auto-session").setup({
        log_level = "error",
        suppressed_dirs = { "~/", "/Users", "/", "/home" },
        auto_save = false,
        auto_restore = false,
        auto_restore_last_session = false,
        root_dir = dir,
        legacy_cmds = false,
      })
    end
  }

}
return spec
