local spec = {
  {
    "rmagatti/auto-session",
    cmd = "AutoSession",
    keys = {
      { "<leader>ss", "<cmd>AutoSession save<CR>", desc = "Save Session" },
      { "<leader>sr", "<cmd>AutoSession restore<CR>", desc = "Restore Session" },
      { "<leader>cr", "<cmd>AutoSession save<CR><cmd>restart<CR>", desc = "Save Session and Restart" },
    },
    config = function()
      -- Exclude terminal, folds, winsize, and winpos so session restore
      -- does not corrupt window heights or leave a blank gap below statusline.
      vim.o.sessionoptions = "blank,buffers,curdir,help,tabpages,localoptions"
      local dir = (os.getenv("XDG_CACHE_HOME") or vim.fn.stdpath("cache")) .. "/nvim_sessions/"
      require("auto-session").setup({
        log_level = "error",
        suppressed_dirs = { "~/", "/Users", "/", "/home" },
        auto_save = false,
        auto_restore = false,
        auto_restore_last_session = false,
        close_unsupported_windows = true,
        bypass_save_filetypes = { "oil", "codecompanion", "qf", "help", "" },
        root_dir = dir,
        legacy_cmds = false,
        save_extra_data = function()
          return require("lazydir.plugins.llm.session").save_visible_chat()
        end,
        restore_extra_data = function(_, data)
          require("lazydir.plugins.llm.session").restore_visible_chat(data)
        end,
      })
    end
  }

}
return spec
