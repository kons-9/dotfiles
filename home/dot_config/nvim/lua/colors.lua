-- all
vim.cmd([[set t_Co=256]])
vim.opt.termguicolors = true
vim.cmd([[syntax enable]])
vim.cmd([[autocmd ColorScheme * highlight Normal      ctermbg=NONE guibg=NONE]])
vim.cmd([[autocmd ColorScheme * highlight NonText     ctermbg=NONE guibg=NONE]])
vim.cmd([[autocmd ColorScheme * highlight SpecialKey  ctermbg=NONE guibg=NONE]])
vim.cmd([[autocmd ColorScheme * highlight EndOfBuffer ctermbg=NONE guibg=NONE]])

-- iceberg

vim.cmd([[autocmd ColorScheme iceberg highlight LineNr      ctermbg=NONE ctermfg=241 guibg=NONE guifg=#444b71]])
vim.cmd([[autocmd ColorScheme iceberg highlight Visual      ctermbg=238 ctermfg=NONE guibg=#272c42 guifg=NONE]])
vim.cmd([[autocmd ColorScheme iceberg highlight CursorLineNr cterm=NONE ctermbg=239 ctermfg=253 guibg=#2a3158 guifg=#cdd1e6]])

-- gruvbox

vim.cmd([[autocmd ColorScheme gruvbox highlight LineNr      ctermbg=NONE ctermfg=241 guibg=NONE guifg=#444b71]])
vim.cmd([[autocmd ColorScheme gruvbox highlight Visual      ctermbg=240 ctermfg=NONE guibg=#272c42 guifg=NONE]])
vim.cmd([[autocmd ColorScheme gruvbox highlight CursorLineNr cterm=NONE ctermbg=239 ctermfg=253 guibg=#2a3158 guifg=#cdd1e6]])
vim.cmd([[autocmd ColorScheme gruvbox highlight EndOfBuffer      ctermfg=233 ctermbg=NONE guibg=NONE]])

-- molokai: 透過背景でもコメントと選択範囲が見分けられるようにする
vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("MolokaiOverrides", { clear = true }),
    pattern = "molokai",
    callback = function()
        vim.api.nvim_set_hl(0, "Comment", { fg = "#9AA5A6", ctermfg = 248, italic = false })
        vim.api.nvim_set_hl(0, "Visual", { bg = "#3B5D87", fg = "#F8F8F2", ctermbg = 24, ctermfg = 255 })
        vim.api.nvim_set_hl(0, "VisualNOS", { link = "Visual" })
    end,
})

vim.cmd.colorscheme("molokai")
