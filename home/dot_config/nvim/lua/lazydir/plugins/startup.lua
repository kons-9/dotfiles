local spec = {
    {
        dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "startup.nvim"),
        name = "startup.nvim",
        lazy = false,
        keys = {
            { "<leader>a", "<cmd>Startup<CR>", desc = "Open startup page", mode = "n" },
        },
        opts = {
            auto_open = true,
            mru_limit = 5,
            actions = {
                { key = "s", label = "Restore session", cmd = "SessionRestore" },
                { key = "e", label = "New file", cmd = "enew" },
                { key = "q", label = "Quit", cmd = "qa" },
            },
        },
        config = function(_, opts)
            local startup = require("startup")
            startup.setup(opts)
            vim.api.nvim_create_autocmd("FileType", {
                group = vim.api.nvim_create_augroup("dotfiles_startup_keys", { clear = true }),
                pattern = "startup",
                callback = function(ev)
                    local km_opts = { buffer = ev.buf, nowait = true, silent = true }
                    vim.keymap.set("n", "j", function() startup.move_next(ev.buf) end, vim.tbl_extend("force", km_opts, { desc = "Next startup item" }))
                    vim.keymap.set("n", "<Down>", function() startup.move_next(ev.buf) end, vim.tbl_extend("force", km_opts, { desc = "Next startup item" }))
                    vim.keymap.set("n", "k", function() startup.move_prev(ev.buf) end, vim.tbl_extend("force", km_opts, { desc = "Previous startup item" }))
                    vim.keymap.set("n", "<Up>", function() startup.move_prev(ev.buf) end, vim.tbl_extend("force", km_opts, { desc = "Previous startup item" }))
                    vim.keymap.set("n", "gg", function() startup.move_first(ev.buf) end, vim.tbl_extend("force", km_opts, { desc = "First startup item" }))
                    vim.keymap.set("n", "G", function() startup.move_last(ev.buf) end, vim.tbl_extend("force", km_opts, { desc = "Last startup item" }))
                    vim.keymap.set("n", "<CR>", function() startup.activate(ev.buf) end, vim.tbl_extend("force", km_opts, { desc = "Activate startup item" }))
                    startup.bind_item_keys(ev.buf)
                end,
            })
        end,
    },
}

return spec
