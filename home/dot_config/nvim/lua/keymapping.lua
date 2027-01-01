-- leader
vim.g.mapleader = ' '

local function map(mode, lhs, rhs, opts)
    vim.keymap.set(mode, lhs, rhs, vim.tbl_extend('force', { silent = true }, opts or {}))
end

-- buflist setting
map('n', '[b', ':bprevious<CR>', { desc = 'previous buffer' })
map('n', ']b', ':bnext<CR>', { desc = 'next buffer' })
map('n', '[B', ':bfirst<CR>', { desc = 'first buffer' })
map('n', ']B', ':blast<CR>', { desc = 'last buffer' })

-- carsor movement
map('n', 'j', 'gj', { desc = 'move down' })
map('n', 'k', 'gk', { desc = 'move up' })

-- command history setting
-- map('c', '<C-p>', '<Tab>', { desc = 'command history up', expr = false, silent = true })
-- map('c', '<C-n>', '<S-Tab>', { desc = 'command history down', expr = false, silent = true })
map('c', '<C-j>', '<C-n>', { desc = 'command history down' })
map('c', '<C-k>', '<C-p>', { desc = 'command history up' })

-- disable arrow
map('n', '<Up>', 'H', { desc = 'move to first' })
map('n', '<Down>', 'L', { desc = 'move to last' })
map('n', '<Left>', '<Nop>', { desc = 'disable arrow' })
map('n', '<Right>', '<Nop>', { desc = 'disable arrow' })

-- first last
map({ 'n', 'o', 'v' }, 'H', '^', { desc = 'move to first' })
map({ 'n', 'o', 'v' }, 'L', '$', { desc = 'move to last' })

-- nohilight
map('n', '<C-h>', ':noh<cr>', { desc = 'nohilight' })
map('n', '<BS>', ':noh<cr>', { desc = 'nohilight' })

-- etc...
map('c', '%%', "getcmdtype()==':' ? expand('%:h').'/' : '%%'", { desc = 'expand parent directory', expr = true })
map('c', 'w!!', 'w !sudo tee > /dev/null %<CR>:e!<CR>', { desc = 'write as sudo' })

-- terminal
map('t', '<Esc>', '<C-\\><C-n>', { desc = 'exit terminal' })
map('n', '<C-[>', '<Esc>', { desc = 'escape' })
map('i', '<C-[>', '<Esc>', { desc = 'escape' })
map('v', '<C-[>', '<Esc>', { desc = 'escape' })

vim.api.nvim_create_autocmd('TermOpen', {
    group = vim.api.nvim_create_augroup('TerminalInsertMode', { clear = true }),
    callback = function()
        vim.cmd.startinsert()
    end,
})
-- map('t', '<C-p>', '<Up>', { desc = 'move up' })
-- map('t', '<C-n>', '<Down>', { desc = 'move down' })

-- add escape for us keyboard
map('t', '<C-]>', '<C-\\><C-n>', { desc = 'exit terminal' })
map('n', '<C-]>', '<Esc>', { desc = 'escape' })
map('i', '<C-]>', '<Esc>', { desc = 'escape' })
map('v', '<C-]>', '<Esc>', { desc = 'escape' })

if not vim.g.vscode then
    require('keymapping.agent_chat').setup()
end
