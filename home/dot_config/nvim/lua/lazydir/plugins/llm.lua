local spec = {
    {
        "nvim-treesitter/nvim-treesitter",
        event = { "BufReadPost", "BufNewFile" },
        cmd = { "TSUpdate", "TSInstall" },
        build = ":TSUpdate",
        config = function()
            if not pcall(vim.treesitter.language.inspect, "yaml") then
                require("nvim-treesitter").install({ "yaml" })
            end
        end,
    },
    {
        -- Markdown / CodeCompanion チャットの控えめな装飾表示
        "MeanderingProgrammer/render-markdown.nvim",
        ft = { "markdown", "codecompanion" },
        dependencies = {
            "nvim-treesitter/nvim-treesitter",
        },
        opts = {
            file_types = { "markdown", "codecompanion" },
            -- モード切替時の再描画によるチラつきを防ぐため常時レンダリングする
            render_modes = true,
            -- ストリーミング応答中の再描画頻度を少し落としてチラつきを抑える
            debounce = 200,
            heading = {
                sign = false,
                icons = {},
                backgrounds = {},
            },
            code = {
                sign = false,
                -- 背景塗りを避け、言語ラベルと細い枠線だけで表示する
                style = "language",
                border = "thin",
                width = "block",
                left_pad = 1,
                right_pad = 1,
            },
            checkbox = {
                enabled = false,
            },
            overrides = {
                filetype = {
                    codecompanion = {
                        -- チャットバッファではカーソル移動ごとの生 Markdown 切替を止める
                        anti_conceal = { enabled = false },
                        -- TODO: Neovim #43228 の修正を含む安定版に揃ったら、この回避策を外す。
                        -- render-markdown がチャットの conceallevel を描画時に 3 へ戻すのを防ぐ。
                        win_options = {
                            conceallevel = { default = 0, rendered = 0 },
                        },
                    },
                },
            },
        },
    },
    {
        "olimorris/codecompanion.nvim",
        lazy = true,
        -- Legacy workflows are opt-in via Ex commands, not implicit Lua loads.
        module = false,
        dependencies = {
            "nvim-lua/plenary.nvim",
            "nvim-treesitter/nvim-treesitter",
        },
        cmd = {
            "CodeCompanion",
            "CodeCompanionChat",
            "CodeCompanionActions",
            "CodeCompanionCmd",
            "CodeCompanionCodeReview",
            "CodeCompanionPiSessions",
        },
        config = function(_, opts)
            require("lazydir.plugins.llm.display").setup()

            local notify = require("wezterm_notify").show
            local group = vim.api.nvim_create_augroup("CodeCompanionNotify", { clear = true })
            vim.api.nvim_create_autocmd("User", {
                group = group,
                pattern = "CodeCompanionChatCreated",
                callback = function(ev)
                    local chat = require("codecompanion").buf_get_chat(ev.data.bufnr)
                    if chat then
                        chat:add_callback("on_completed", function(_, result)
                            if result.status == "success" and not result.error then
                                notify("応答が完了しました", "CodeCompanion")
                            end
                        end)
                    end
                end,
            })

            vim.api.nvim_create_autocmd("User", {
                group = group,
                pattern = "CodeCompanionChatDone",
                callback = function() vim.cmd("silent! checktime") end,
            })
            require("codecompanion").setup(opts)
            require("lazydir.plugins.llm.patch").setup()
            vim.api.nvim_create_user_command("CodeCompanionPiSessions", function()
                require("lazydir.plugins.llm.session").open()
            end, { desc = "Legacy CodeCompanion Pi session list" })
        end,
        opts = function()
            local display = require("lazydir.plugins.llm.display")
            return {
                opts = {
                    language = "Japanese",
                },
                display = {
                    action_palette = { provider = "telescope", opts = {} },
                    chat = {
                        token_count = display.format,
                        title = {
                            position = "winbar",
                            text = {
                                -- 右上の winbar に model/effort と累計トークン・コストを表示する
                                winbar = display.format_winbar,
                            },
                        },
                        input = {
                            layout = "split",
                            height = 8,
                        },
                        window = {
                            layout = "vertical",
                            width = 0.45,
                            opts = {
                                wrap = true,
                                linebreak = true,
                                breakindent = true,
                                number = false,
                                relativenumber = false,
                                signcolumn = "no",
                                conceallevel = 0, -- 修正版の stable が出るまでの回避策
                            },
                        },
                        show_header_separator = false,
                        show_reasoning = true,
                        fold_reasoning = true,
                    },
                },
                adapters = {
                    http = {
                        opts = {
                            show_presets = false,
                        },
                    },
                    acp = {
                        opts = {
                            show_presets = false,
                        },
                        copilot_acp = function()
                            return require("codecompanion.adapters").extend("copilot_acp")
                        end,
                        pi = function()
                            local helpers = require("codecompanion.adapters.acp.helpers")
                            return {
                                name = "pi",
                                formatted_name = "Pi",
                                type = "acp",
                                roles = {
                                    llm = "assistant",
                                    user = "user",
                                },
                                commands = {
                                    default = { "pi-acp" },
                                },
                                defaults = {
                                    mcpServers = {},
                                    timeout = 20000,
                                },
                                parameters = {
                                    protocolVersion = 1,
                                    clientCapabilities = {
                                        fs = { readTextFile = true, writeTextFile = true },
                                    },
                                    clientInfo = {
                                        name = "CodeCompanion.nvim",
                                        version = "1.0.0",
                                    },
                                },
                                handlers = {
                                    lifecycle = {
                                        setup = function()
                                            return true
                                        end,
                                        auth = function()
                                            return true
                                        end,
                                    },
                                    request = {
                                        build_messages = helpers.build_messages,
                                    },
                                },
                            }
                        end,
                    },
                },
                prompt_library = require("lazydir.plugins.llm.prompts"),
                interactions = {
                    chat = {
                        adapter = "pi",
                        slash_commands = {
                            -- チャット／入力欄で ACP 設定をローカルに開く（Pi へ送信しない）
                            ["acp_session_options"] = {
                                keymaps = {
                                    modes = { n = { "gO" } },
                                },
                            },
                        },
                    },
                    inline = {
                        adapter = "pi",
                    },
                },
            }
        end,
    },
}

return spec
