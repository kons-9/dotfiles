return {
    {
        "folke/snacks.nvim",
        priority = 1000,
        lazy = false,
        opts = {
            explorer = {
                enabled = true,
                replace_netrw = false,
            },
            picker = {
                enabled = true,
            },
        },
    },
    {
        dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "tree.nvim"),
        name = "tree.nvim",
        dependencies = { "nvim-tree/nvim-web-devicons" },
        cmd = { "Tree", "TreeToggle" },
        keys = {
            { "<leader>tt", "<cmd>Tree<CR>", desc = "Open tree", silent = true },
        },
        opts = {},
        config = function(_, opts)
            local tree = require("tree")
            tree.setup(opts)
            vim.api.nvim_create_autocmd("FileType", {
                group = vim.api.nvim_create_augroup("dotfiles_tree_keys", { clear = true }),
                pattern = "tree",
                callback = function(ev)
                    local km_opts = { buffer = ev.buf, silent = true, nowait = true }
                    vim.keymap.set("n", "<CR>", tree.enter, vim.tbl_extend("force", km_opts, {
                        desc = "Tree: open file or toggle directory",
                    }))
                    vim.keymap.set("n", "-", tree.parent, vim.tbl_extend("force", km_opts, {
                        desc = "Tree: navigate to parent directory",
                    }))
                    vim.keymap.set("n", "<C-l>", tree.refresh, vim.tbl_extend("force", km_opts, {
                        desc = "Tree: refresh from disk",
                    }))
                    vim.keymap.set("n", "q", tree.close, vim.tbl_extend("force", km_opts, {
                        desc = "Tree: close window",
                    }))
                    vim.keymap.set("n", "p", tree.paste, vim.tbl_extend("force", km_opts, {
                        desc = "Tree: paste (into dir if on dir line)",
                    }))
                    vim.keymap.set("n", "g.", tree.toggle_hidden, {
                        buffer = ev.buf,
                        silent = true,
                        desc = "Tree: toggle hidden and Git-ignored files",
                    })
                    vim.keymap.set("n", "gx", tree.open_external, {
                        buffer = ev.buf,
                        silent = true,
                        desc = "Tree: open with default application",
                    })
                end,
            })
        end,
    },
}
