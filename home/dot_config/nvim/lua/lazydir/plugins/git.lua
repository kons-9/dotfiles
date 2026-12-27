local spec = {
    {
        -- 普段の編集バッファの左端に Git 変更箇所を常時表示する
        "lewis6991/gitsigns.nvim",
        event = { "BufReadPre", "BufNewFile" },
        init = function()
            -- AI や外部ツールによるファイル変更を自動でバッファへ反映する
            vim.o.autoread = true
            vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter", "CursorHold" }, {
                group = vim.api.nvim_create_augroup("GitsignsAutoChecktime", { clear = true }),
                callback = function()
                    if vim.fn.mode() ~= "c" then
                        vim.cmd("silent! checktime")
                    end
                end,
            })
            -- CodeCompanion の応答完了時にも即座にバッファを再読み込みする
            vim.api.nvim_create_autocmd("User", {
                group = "GitsignsAutoChecktime",
                pattern = "CodeCompanionChatDone",
                callback = function()
                    vim.cmd("silent! checktime")
                end,
            })
        end,
        opts = {
            on_attach = function(bufnr)
                local gs = require("gitsigns")
                local map = function(mode, lhs, rhs, desc)
                    vim.keymap.set(mode, lhs, rhs, { buffer = bufnr, desc = desc })
                end

                -- 変更箇所（ハンク）間の移動（diff モード中は標準の ]c / [c に委譲）
                map("n", "]h", function()
                    if vim.wo.diff then
                        vim.cmd.normal({ "]c", bang = true })
                    else
                        gs.nav_hunk("next")
                    end
                end, "Next Hunk")

                map("n", "[h", function()
                    if vim.wo.diff then
                        vim.cmd.normal({ "[c", bang = true })
                    else
                        gs.nav_hunk("prev")
                    end
                end, "Prev Hunk")

                -- ハンク単位の差分プレビュー・承諾（ステージ）・差し戻し（リセット）
                map("n", "<leader>hp", gs.preview_hunk_inline, "Preview Hunk Inline")
                map("n", "<leader>hP", gs.preview_hunk, "Preview Hunk Floating")
                map("n", "<leader>hs", gs.stage_hunk, "Stage Hunk (Accept)")
                map("v", "<leader>hs", function()
                    gs.stage_hunk({ vim.fn.line("."), vim.fn.line("v") })
                end, "Stage Selected Hunk")
                map("n", "<leader>hr", gs.reset_hunk, "Reset Hunk (Revert)")
                map("v", "<leader>hr", function()
                    gs.reset_hunk({ vim.fn.line("."), vim.fn.line("v") })
                end, "Reset Selected Hunk")
                map("n", "<leader>hS", gs.stage_buffer, "Stage Buffer")
                map("n", "<leader>hR", gs.reset_buffer, "Reset Buffer")
                map("n", "<leader>hd", gs.diffthis, "Diff This")

                -- 差分比較の基準を HEAD と CodeCompanion の編集前スナップショットで切り替える
                map("n", "<leader>hb", function()
                    if vim.b[bufnr].gitsigns_cc_baseline then
                        vim.b[bufnr].gitsigns_cc_baseline = false
                        gs.reset_base()
                        vim.notify("Gitsigns base: HEAD", vim.log.levels.INFO)
                    else
                        local ref = "refs/worktree/codecompanion/baseline"
                        local ok = vim.fn.systemlist({ "git", "rev-parse", "--verify", "--quiet", ref })
                        if vim.v.shell_error ~= 0 or #ok == 0 then
                            vim.notify("CodeCompanion baseline ref not found", vim.log.levels.WARN)
                            return
                        end
                        vim.b[bufnr].gitsigns_cc_baseline = true
                        gs.change_base(ref)
                        vim.notify("Gitsigns base: CodeCompanion baseline", vim.log.levels.INFO)
                    end
                end, "Toggle CodeCompanion Baseline Diff")
            end,
        },
    },
    {
        "pwntester/octo.nvim",
        event = "VeryLazy",
        config = function()
            require("octo").setup(
                {
                    suppress_missing_scope = {
                        projects_v2 = true,
                    },
                }
            )
        end,
    },
    {
        "kdheepak/lazygit.nvim",
        cmd = {
            "LazyGit",
            "LazyGitConfig",
            "LazyGitCurrentFile",
            "LazyGitFilter",
            "LazyGitFilterCurrentFile",
        },
        -- LazyGit 本体と Telescope 連携をここに一本化
        dependencies = {
            "nvim-lua/plenary.nvim",
            "nvim-telescope/telescope.nvim",
        },
        config = function()
            pcall(function()
                require("telescope").load_extension("lazygit")
            end)
        end,
        keys = {
            { "<leader>lg", "<cmd>LazyGit<cr>", desc = "LazyGit" },
            {
                "<leader>fgl",
                '<cmd>lua require("telescope").extensions.lazygit.lazygit{}<cr>',
                desc = "Find lazygit",
                mode = "n",
            },
            {
                "<leader><leader>lg",
                '<cmd>lua require("telescope").extensions.lazygit.lazygit{}<cr>',
                desc = "Find lazygit",
                mode = "n",
            },
        }
    }
}

return spec
