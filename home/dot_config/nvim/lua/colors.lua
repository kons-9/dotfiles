vim.opt.termguicolors = true

local function update_highlight(name, overrides)
    -- Match :highlight: preserve the group's own attributes, but break any link.
    local current = vim.api.nvim_get_hl(0, { name = name })
    local highlight = vim.tbl_extend("force", current, overrides)
    highlight.link = nil
    highlight.cterm = highlight.cterm or {} -- Do not inherit GUI styles in cterm.
    vim.api.nvim_set_hl(0, name, highlight)
end

local group = vim.api.nvim_create_augroup("ColorschemeOverrides", { clear = true })

vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    pattern = { "iceberg", "gruvbox" },
    callback = function(event)
        update_highlight("LineNr", { bg = "NONE", fg = "#444b71", ctermbg = "NONE", ctermfg = 241 })
        update_highlight("Visual", {
            bg = "#272c42",
            fg = "NONE",
            ctermbg = event.match == "iceberg" and 238 or 240,
            ctermfg = "NONE",
        })
        update_highlight("CursorLineNr", { bg = "#2a3158", fg = "#cdd1e6", ctermbg = 239, ctermfg = 253, cterm = {} })
        if event.match == "gruvbox" then
            update_highlight("EndOfBuffer", { ctermfg = 233 })
        end
    end,
})

-- molokai: 透過背景でもコメントと選択範囲が見分けられるようにする
vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    pattern = "molokai",
    callback = function()
        vim.api.nvim_set_hl(0, "Comment", { fg = "#9AA5A6", ctermfg = 248, italic = false })
        vim.api.nvim_set_hl(0, "Visual", { bg = "#3B5D87", fg = "#F8F8F2", ctermbg = 24, ctermfg = 255 })
        vim.api.nvim_set_hl(0, "VisualNOS", { link = "Visual" })
    end,
})

vim.cmd.colorscheme("tokyonight-moon")
