local M = {}

local function osc_field(text)
    return (text:gsub("[%z\1-\31\127;]", " "))
end

function M.show(message, title)
    title = title or "Neovim"
    local in_wezterm = vim.env.WEZTERM_PANE or vim.env.TERM_PROGRAM == "WezTerm"
    if in_wezterm and not vim.env.TMUX and vim.api.nvim_ui_send and #vim.api.nvim_list_uis() > 0 then
        vim.api.nvim_ui_send(("\27]777;notify;%s;%s\27\\"):format(osc_field(title), osc_field(message)))
        return
    end
    vim.notify(message, vim.log.levels.INFO, { title = title })
end

return M
