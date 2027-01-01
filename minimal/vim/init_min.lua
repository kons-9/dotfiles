vim.g.mapleader = ' '

-- Make the bundled colorscheme available when started with -u init_min.lua.
vim.opt.runtimepath:prepend(vim.fn.expand('<sfile>:p:h'))

-- Files and windows
vim.opt.fileencoding = 'utf-8'
vim.opt.fileencodings = 'ucs-boms,utf-8,euc-jp,cp932'
vim.opt.fileformats = 'unix,dos,mac'
vim.opt.ambiwidth = 'single'
vim.opt.splitright = true
vim.opt.hidden = true
vim.opt.autowrite = true

-- Display
vim.opt.laststatus = 2
vim.opt.showmode = false
vim.opt.ruler = false
vim.opt.number = true
vim.opt.relativenumber = false
vim.opt.cursorline = true
vim.opt.showmatch = true
vim.opt.matchtime = 2
vim.opt.whichwrap = 'b,s,h,l,<,>,[,]'

-- Indentation, completion, and search
vim.opt.expandtab = true
vim.opt.tabstop = 4
vim.opt.softtabstop = 4
vim.opt.shiftwidth = 4
vim.opt.autoindent = true
vim.opt.smartindent = true
vim.opt.completeopt = 'menu,menuone'
vim.opt.incsearch = true
vim.opt.ignorecase = true
vim.opt.smartcase = true
vim.opt.hlsearch = true
vim.opt.history = 5000
vim.opt.wildmenu = true
vim.opt.wildchar = 9 -- Tab
vim.opt.wildcharm = 9
vim.opt.wildmode = 'full'

-- Buffer navigation
vim.keymap.set('n', '[b', '<Cmd>bprevious<CR>', { silent = true, desc = 'Previous buffer' })
vim.keymap.set('n', ']b', '<Cmd>bnext<CR>', { silent = true, desc = 'Next buffer' })
vim.keymap.set('n', '[B', '<Cmd>bfirst<CR>', { silent = true, desc = 'First buffer' })
vim.keymap.set('n', ']B', '<Cmd>blast<CR>', { silent = true, desc = 'Last buffer' })

-- Cursor movement
vim.keymap.set('n', 'j', 'gj', { desc = 'Move down one display line' })
vim.keymap.set('n', 'k', 'gk', { desc = 'Move up one display line' })
vim.keymap.set('n', '<Up>', 'H', { desc = 'Move to top of window' })
vim.keymap.set('n', '<Down>', 'L', { desc = 'Move to bottom of window' })
vim.keymap.set('n', '<Left>', '<Nop>')
vim.keymap.set('n', '<Right>', '<Nop>')
vim.keymap.set({ 'n', 'o', 'v' }, 'H', '^', { desc = 'First nonblank character' })
vim.keymap.set({ 'n', 'o', 'v' }, 'L', '$', { desc = 'End of line' })

-- Command line and search
vim.keymap.set('c', '<C-p>', '<Up>', { desc = 'Previous matching command' })
vim.keymap.set('c', '<C-n>', '<Down>', { desc = 'Next matching command' })
vim.keymap.set('c', '<C-j>', '<C-n>', { desc = 'Next history entry' })
vim.keymap.set('c', '<C-k>', '<C-p>', { desc = 'Previous history entry' })
vim.keymap.set('c', '%%', function()
    if vim.fn.getcmdtype() ~= ':' then
        return '%%'
    end
    local directory = vim.fn.expand('%:h')
    return vim.fn.fnameescape(directory == '' and '.' or directory) .. '/'
end, { expr = true, desc = 'Expand current file directory' })
vim.keymap.set('n', '<C-h>', '<Cmd>nohlsearch<CR>', { silent = true, desc = 'Clear search highlight' })
vim.keymap.set('n', '<BS>', '<Cmd>nohlsearch<CR>', { silent = true, desc = 'Clear search highlight' })
vim.keymap.set('s', 'w!!', 'w !sudo tee > /dev/null %<CR> :e!<CR', { silent = true, desc = 'Write as sudo' })

-- Terminal
vim.keymap.set('t', '<Esc>', '<C-\\><C-n>', { desc = 'Leave terminal mode' })
vim.keymap.set('t', '<C-[>', '<C-\\><C-n>', { desc = 'Leave terminal mode' })

local group = vim.api.nvim_create_augroup('MinimalConfig', { clear = true })
vim.api.nvim_create_autocmd('TermOpen', {
    group = group,
    callback = function()
        vim.cmd.startinsert()
    end,
})

vim.api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = 'help',
    callback = function()
        vim.api.nvim_win_set_config(0, { split = 'right', win = -1 })
    end,
})

vim.api.nvim_create_autocmd({ 'BufEnter', 'FocusGained', 'InsertLeave', 'WinEnter' }, {
    group = group,
    callback = function()
        if vim.opt_local.number:get() and vim.api.nvim_get_mode().mode:sub(1, 1) ~= 'i' then
            vim.opt_local.relativenumber = true
        end
    end,
})
vim.api.nvim_create_autocmd({ 'BufLeave', 'FocusLost', 'InsertEnter', 'WinLeave' }, {
    group = group,
    callback = function()
        if vim.opt_local.number:get() then
            vim.opt_local.relativenumber = false
        end
    end,
})

vim.api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = { 'markdown', 'text', 'gitcommit' },
    callback = function()
        vim.opt_local.spelllang = 'en,cjk'
        vim.opt_local.spell = true
    end,
})
