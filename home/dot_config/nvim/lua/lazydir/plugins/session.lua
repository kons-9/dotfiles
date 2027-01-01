local function is_stale_codecompanion_winbar(winbar)
  if type(winbar) ~= "string" or winbar == "" then
    return false
  end
  return winbar:find("codecompanion.interactions.chat.ui.title", 1, true) ~= nil
    or winbar:find("codecompanion_chat_input", 1, true) ~= nil
end

local function clean_stale_codecompanion_winbars()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) then
      local ok, wb = pcall(function()
        return vim.wo[win].winbar
      end)
      if ok and is_stale_codecompanion_winbar(wb) then
        pcall(function()
          vim.wo[win].winbar = ""
        end)
      end
    end
  end
end

-- mksession with 'blank' writes ordinary AgentChat splits as empty panes.
-- Identify their literal bar markers, not arbitrary empty editor panes.
local function clean_restored_chat_windows()
  local api = vim.api
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_is_valid(win) then
      local bar, buf = vim.wo[win].winbar, api.nvim_win_get_buf(win)
      local marked = bar:find("%#ChatPreviewTitle#", 1, true)
        or bar:find("%#AgentChatDetailTitle#", 1, true)
        or vim.wo[win].statusline:find("%#ChatPreviewFooter#", 1, true)
      if marked
        and api.nvim_buf_get_name(buf) == ""
        and not vim.bo[buf].modified
        and api.nvim_buf_line_count(buf) == 1
        and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
      then
        local tab = api.nvim_win_get_tabpage(win)
        local non_floating = 0
        for _, w in ipairs(api.nvim_tabpage_list_wins(tab)) do
          if api.nvim_win_is_valid(w) then
            local ok_cfg, cfg = pcall(api.nvim_win_get_config, w)
            if not (ok_cfg and type(cfg) == "table" and cfg.relative ~= nil and cfg.relative ~= "") then
              non_floating = non_floating + 1
            end
          end
        end
        if non_floating > 1 then
          pcall(api.nvim_win_close, win, false)
        else
          vim.wo[win].winbar = ""
          vim.wo[win].statusline = ""
          vim.wo[win].winhighlight = ""
          vim.wo[win].winfixheight = false
        end
      end
    end
  end
end

local spec = {
  {
    dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "session.nvim"),
    name = "session.nvim",
    cmd = { "SessionSave", "SessionRestore" },
    keys = {
      { "<leader>ss", "<cmd>SessionSave<CR>", desc = "Save Session" },
      { "<leader>sr", "<cmd>SessionRestore<CR>", desc = "Restore Session" },
      { "<leader>cr", "<cmd>SessionSave<CR><cmd>restart<CR>", desc = "Save Session and Restart" },
    },
    config = function()
      local dir = (os.getenv("XDG_CACHE_HOME") or vim.fn.stdpath("cache")) .. "/nvim_sessions/"
      local uv = vim.uv or vim.loop
      require("session").setup({
        root_dir = dir,
        suppressed_dirs = { "~/", "/Users", "/", "/home" },
        -- Exclude terminal, folds, winsize, and winpos so session restore
        -- does not corrupt window heights or leave a blank gap below statusline.
        -- Editor sessions do not restore chat clients. Use AgentChat's list
        -- (or an explicit CodeCompanion command) to open a conversation.
        sessionoptions = "blank,buffers,curdir,help,tabpages,localoptions",
        transient_filetypes = {
          "codecompanion",
          "codecompanion_chat_input",
          "pi_sessions",
          "oil",
          "TelescopePrompt",
          "snacks_picker_input",
          "snacks_picker_list",
          "snacks_picker_preview",
          "lazy",
          "mason",
        },
        is_transient_buf = function(bufnr)
          local name = vim.api.nvim_buf_get_name(bufnr)
          if name == "" then
            return false
          end
          if name:find("[CodeCompanion]", 1, true) == nil
            and name:find("codecompanion_chat_input", 1, true) == nil
          then
            return false
          end
          local st = uv.fs_stat(name)
          if st and st.type == "file" then
            return false
          end
          return true
        end,
        before_restore = function()
          -- Prevent stale session localoptions winbar expressions from crashing
          -- before codecompanion is lazy-loaded.
          _G.codecompanion_chat_metadata = _G.codecompanion_chat_metadata or {}
          clean_stale_codecompanion_winbars()
        end,
        after_restore = function()
          clean_restored_chat_windows()
          clean_stale_codecompanion_winbars()
        end,
      })
    end,
  },
}

return spec
