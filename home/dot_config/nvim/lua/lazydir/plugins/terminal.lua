local spec = {
    {
        dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "term.nvim"),
        name = "term.nvim",
        cmd = { "TermToggle", "TermToggleAll", "TermFloat" },
        keys = {
            { "<leader><C-t>", "<cmd>TermToggle 20<CR>", mode = "n", silent = true, desc = "Toggle terminal" },
            { "<C-t>", "<C-\\><C-n><cmd>TermToggleAll<CR>", mode = "t", silent = true, desc = "Toggle all terminal" },
        },
        opts = {
            height = 20,
        },
    },
}

return spec
