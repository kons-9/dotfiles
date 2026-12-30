local spec = {
    {
        "nvim-treesitter/nvim-treesitter",
        build = ":TSUpdate",
        config = function()
            require("nvim-treesitter").install({ "yaml" })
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
        },
        keys = {
            {
                "ga",
                function()
                    local config = require("codecompanion.config")
                    if not config.can_send_code() then
                        vim.notify("CodeCompanion: コードの共有が無効です", vim.log.levels.WARN)
                        return
                    end
                    local context = require("codecompanion.utils.context").get(vim.api.nvim_get_current_buf())
                    if not context.is_visual or not context.lines or #context.lines == 0 then
                        return
                    end
                    local cc = require("codecompanion")
                    local chat = cc.last_chat() or cc.chat({ stop_context_insertion = true })
                    if not chat then
                        return
                    end
                    chat.buffer_context = context
                    chat.ui:open()

                    local reference = require("codecompanion.triggers").mappings.editor_context .. "{selection}"
                    local input = chat.ui.input
                    if not input or not input:get_prompt():find(reference, 1, true) then
                        chat.prompt:add({ content = reference .. " " })
                    end
                    if input and input:is_visible() then
                        input:focus()
                    end
                end,
                mode = "x",
                desc = "Reference Selection in CodeCompanion Chat",
            },
            { "<leader>cc", "<cmd>CodeCompanionChat Toggle<CR>", mode = { "n", "v" }, desc = "CodeCompanion Chat" },
            { "<leader>cn", "<cmd>CodeCompanionChat<CR>",        mode = { "n", "v" }, desc = "CodeCompanion New Chat" },
            {
                "<leader>cs",
                function()
                    require("lazydir.plugins.llm.session").open()
                end,
                mode = "n",
                desc = "Pi Sessions",
            },
            { "<leader>ca",  "<cmd>CodeCompanionActions<CR>",            mode = { "n", "v" }, desc = "CodeCompanion Actions" },
            { "<leader>ci",  "<cmd>CodeCompanion<CR>",                   mode = { "n", "v" }, desc = "CodeCompanion Inline" },
            { "<leader>cR",  "<cmd>CodeCompanionCodeReview<CR>",         mode = "n",          desc = "CodeCompanion Review" },
            { "<leader>cm",  "<cmd>CodeCompanionCodeReview Comment<CR>", mode = { "n", "v" }, desc = "CodeCompanion Review Comment" },
        },
        config = function(_, opts)
            require("lazydir.plugins.llm.display").setup()

            local notify = require("notify").show
            vim.api.nvim_create_autocmd("User", {
                group = vim.api.nvim_create_augroup("CodeCompanionNotify", { clear = true }),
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

            require("codecompanion").setup(opts)
            require("lazydir.plugins.llm.patch").setup()
        end,
        opts = {
            opts = {
                language = "Japanese",
            },
            display = {
                action_palette = { provider = "telescope", opts = {} },
                chat = {
                    token_count = require("lazydir.plugins.llm.display").format,
                    title = {
                        position = "winbar",
                        text = {
                            -- 右上の winbar に model/effort と累計トークン・コストを表示する
                            winbar = require("lazydir.plugins.llm.display").format_winbar,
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
                                modes = { n = { "gO", "<leader>co" } },
                            },
                        },
                    },
                },
                inline = {
                    adapter = "pi",
                },
            },
        },
    },
}

return spec
