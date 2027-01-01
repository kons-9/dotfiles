local M = {}

local function osc_field(text)
  -- Keep delimiters and control characters out of the OSC payload.
  return (tostring(text or ""):gsub("[%z\1-\31\127;]", " "))
end

local function has_tui()
  for _, ui in ipairs(vim.api.nvim_list_uis()) do
    local client = vim.api.nvim_get_chan_info(ui.chan).client
    if client and client.name == "nvim-tui" then
      return true
    end
  end
  return false
end

---Show a desktop notification in WezTerm, or notify inside Neovim.
---@param message string
---@param title? string
function M.show(message, title)
  title = title or "Neovim"
  local in_wezterm = vim.env.WEZTERM_PANE or vim.env.TERM_PROGRAM == "WezTerm"
  if in_wezterm and not vim.env.TMUX and vim.api.nvim_ui_send and has_tui() then
    local payload = ("\27]777;notify;%s;%s\27\\"):format(osc_field(title), osc_field(message))
    vim.api.nvim_ui_send(payload)
    return
  end
  vim.notify(message, vim.log.levels.INFO, { title = title })
end

return M
