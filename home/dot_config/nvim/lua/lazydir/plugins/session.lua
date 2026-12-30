local function save_and_restart()
  if vim.fn.exists(":restart") ~= 2 then
    vim.notify("This Neovim version does not support :restart", vim.log.levels.WARN)
    return
  end

  -- Do not force-write or restart if any file cannot be saved.
  vim.cmd.wall()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buf].buftype == "" and vim.bo[buf].modified then
      vim.notify("Restart cancelled: unsaved buffer " .. vim.fn.bufname(buf), vim.log.levels.WARN)
      return
    end
  end

  local name = vim.fn.getcwd()
  if require("auto-session").save_session(name) then
    vim.cmd.restart('lua require("auto-session").restore_session(' .. string.format("%q", name) .. ')')
  end
end

local spec = {
  {
    "rmagatti/auto-session",
    lazy = false,
    cmd = "AutoSession",
    keys = {
      { "<leader>ss", "<cmd>AutoSession save<CR>", desc = "Save Session" },
      { "<leader>sr", "<cmd>AutoSession restore<CR>", desc = "Restore Session" },
      { "<leader>cr", save_and_restart, desc = "Save Files and Session, then Restart" },
    },
    config = function()
      -- Avoid restoring dead terminal buffers and broken folds.
      vim.o.sessionoptions = "blank,buffers,curdir,help,tabpages,winsize,winpos,localoptions"
      local dir = (os.getenv("XDG_CACHE_HOME") or vim.fn.stdpath("cache")) .. "/nvim_sessions/"
      require("auto-session").setup({
        log_level = "error",
        suppressed_dirs = { "~/", "/Users", "/", "/home" },
        auto_save = true,
        auto_restore = true,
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
