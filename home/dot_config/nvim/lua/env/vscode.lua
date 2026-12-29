vim.opt.incsearch = true
vim.opt.ignorecase = true
vim.opt.smartcase = true
vim.opt.hlsearch = true

vim.keymap.set({ 'x', 'n', 'o' }, 'gc', '<Plug>VSCodeCommentary', { remap = true })
vim.keymap.set('n', 'gcc', '<Plug>VSCodeCommentaryLine', { remap = true })
vim.opt.clipboard:append('unnamed')
