-- Open help in a vertical split on the right.
vim.api.nvim_create_autocmd('FileType', {
    group = vim.api.nvim_create_augroup('HelpWindow', { clear = true }),
    pattern = 'help',
    callback = function()
        vim.api.nvim_win_set_config(0, { split = 'right', win = -1 })
    end,
})

-- Linux clipboard: prefer a usable local provider, then OSC 52.
if vim.uv.os_uname().sysname == 'Linux' then
    local function has(cmd)
        return vim.fn.executable(cmd) == 1
    end

    if vim.env.WAYLAND_DISPLAY and has('wl-copy') and has('wl-paste') then
        vim.g.clipboard = 'wl-copy'
    elseif vim.env.DISPLAY and has('xclip') then
        vim.g.clipboard = 'xclip'
    elseif vim.env.TMUX and has('tmux') then
        vim.g.clipboard = 'tmux'
    else
        vim.g.clipboard = 'osc52'
    end
end

--window
vim.opt.splitright = true
-- buffer
vim.opt.hidden = true
vim.opt.autowrite = true
vim.opt.undofile = true

-- status line
vim.opt.laststatus = 2
vim.opt.showmode = false
vim.opt.showcmd = true
vim.opt.ruler = false

-- commandmode
vim.opt.wildmenu = true
vim.opt.history = 5000

-- tab indent
vim.opt.expandtab = true
vim.opt.tabstop = 4
vim.opt.softtabstop = 4
vim.opt.autoindent = true
vim.opt.smartindent = true
vim.opt.shiftwidth = 4

-- string
-- only capital letter
vim.opt.incsearch = true
vim.opt.ignorecase = true
vim.opt.smartcase = true
vim.opt.hlsearch = true

-- <C-h> setting
-- I use Karabiner-element and here, I change <C-h> to delete.
-- vim.opt.backspace = 'indent,eol,start'

-- (){} corresponding
vim.opt.showmatch = true
vim.opt.matchtime = 2

vim.opt.whichwrap = "b,s,h,l,<,>,[,],~"
vim.opt.relativenumber = true
vim.opt.number = true

local numbertoggle = vim.api.nvim_create_augroup("numbertoggle", { clear = true })
vim.api.nvim_create_autocmd({ "BufEnter", "FocusGained", "InsertLeave", "WinEnter" }, {
    group = numbertoggle,
    pattern = "*",
    callback = function()
        if vim.wo.number and vim.api.nvim_get_mode().mode:sub(1, 1) ~= 'i' then
            vim.wo.relativenumber = true
        end
    end,
})
vim.api.nvim_create_autocmd({ "BufLeave", "FocusLost", "InsertEnter", "WinLeave" }, {
    group = numbertoggle,
    pattern = "*",
    callback = function()
        if vim.wo.number then
            vim.wo.relativenumber = false
        end
    end,
})

vim.opt.cursorline = true
-- vim.opt.completeopt = 'menu,menuone'
-- vim.opt.completeopt = "popup"

vim.opt.wildcharm = ("\t"):byte()
vim.opt.wildchar = ("\t"):byte()
vim.opt.wildmode = "full"

-- spell checker
local spell = vim.api.nvim_create_augroup("spell", { clear = true })
vim.api.nvim_create_autocmd("FileType", {
    group = spell,
    pattern = { "markdown", "text", "gitcommit" },
    callback = function(ev)
        vim.wo.spell = true
        vim.bo[ev.buf].spelllang = 'en,cjk'
    end,
})

local filetype = vim.api.nvim_create_augroup("filetype", { clear = true })
vim.api.nvim_create_autocmd({ "BufNewFile", "BufRead" }, {
    group = filetype,
    pattern = { "*.mak", "*.mk", "Makefile", "makefile", "Makefile.*", "makefile.*" },
    callback = function()
        vim.bo[vim.api.nvim_get_current_buf()].filetype = "make"
    end,
})
vim.api.nvim_create_autocmd("FileType", {
    group = filetype,
    pattern = "systemverilog",
    callback = function()
        vim.bo.commentstring = "//%s"
    end,
})
vim.api.nvim_create_autocmd("FileType", {
    group = filetype,
    pattern = "promela",
    callback = function()
        vim.bo.commentstring = "/* %s */"
    end,
})

-- AI や外部ツールによるファイル変更を自動でバッファへ反映する
vim.o.autoread = true
local autoread_group = vim.api.nvim_create_augroup("AutoChecktime", { clear = true })
local last_focus_check_ms = 0
local last_buf_check_ms = 0
vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter", "CursorHold" }, {
    group = autoread_group,
    callback = function(ev)
        if vim.fn.mode() == "c" or vim.fn.getcmdwintype() ~= "" then
            return
        end
        if ev.buf and vim.api.nvim_buf_is_valid(ev.buf) and vim.bo[ev.buf].buftype ~= "" then
            return
        end
        local now = vim.uv.now()
        if ev.event == "FocusGained" then
            if now - last_focus_check_ms < 1000 then
                return
            end
            last_focus_check_ms = now
            vim.cmd("silent! checktime")
        else
            if now - last_buf_check_ms < 1500 then
                return
            end
            last_buf_check_ms = now
            if ev.event == "BufEnter" and ev.buf and vim.api.nvim_buf_is_valid(ev.buf) then
                vim.cmd("silent! checktime " .. ev.buf)
            else
                vim.cmd("silent! checktime")
            end
        end
    end,
})
vim.api.nvim_create_autocmd("User", {
    group = autoread_group,
    pattern = "AgentChatTurnDone",
    callback = function()
        vim.cmd("silent! checktime")
    end,
})

-- :messages の内容を通常バッファ（yy / 検索可能）に開く
vim.api.nvim_create_user_command("Messages", function()
    local out = vim.api.nvim_exec2("messages", { output = true }).output
    vim.cmd("botright new")
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(out, "\n", { plain = true }))
    vim.cmd("normal! G")
end, { desc = "Open :messages in a scratch buffer" })
