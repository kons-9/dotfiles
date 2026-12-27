local spec = {
    {
        "github/copilot.vim",
        config = function()
            vim.cmd [[
        let g:copilot_filetypes = {
          \ '*': v:true,
          \ }
      ]]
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
        init = function()
            require("pi_sessions").setup()
            require("pi_usage").setup()
        end,
        cmd = {
            "CodeCompanion",
            "CodeCompanionChat",
            "CodeCompanionActions",
            "CodeCompanionCmd",
            "CodeCompanionCodeReview",
        },
        keys = {
            { "<leader>cc", "<cmd>CodeCompanionChat Toggle<CR>", mode = { "n", "v" }, desc = "CodeCompanion Chat" },
            { "<leader>cn", "<cmd>CodeCompanionChat<CR>",        mode = { "n", "v" }, desc = "CodeCompanion New Chat" },
            {
                "<leader>cs",
                function()
                    require("pi_sessions").open()
                end,
                mode = "n",
                desc = "Pi Sessions",
            },
            { "<leader>ca",  "<cmd>CodeCompanionActions<CR>", mode = { "n", "v" }, desc = "CodeCompanion Actions" },
            { "<leader>ci",  "<cmd>CodeCompanion<CR>",        mode = { "n", "v" }, desc = "CodeCompanion Inline" },
            { "<leader>cr",  "<cmd>CodeCompanionCodeReview<CR>", mode = "n", desc = "CodeCompanion Review" },
            { "<leader>cm",  "<cmd>CodeCompanionCodeReview Comment<CR>", mode = { "n", "v" }, desc = "CodeCompanion Review Comment" },
            { "<leader>faa", "<cmd>CodeCompanionActions<CR>", mode = { "n", "v" }, desc = "CodeCompanion Actions" },
            {
                "<leader>fac",
                function()
                    local pickers = require("telescope.pickers")
                    local finders = require("telescope.finders")
                    local conf = require("telescope.config").values
                    local actions = require("telescope.actions")
                    local action_state = require("telescope.actions.state")
                    local cc = require("codecompanion")

                    local entries = {}
                    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
                        if vim.api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].filetype == "codecompanion" then
                            local name = vim.api.nvim_buf_get_name(bufnr)
                            local title = name ~= "" and vim.fn.fnamemodify(name, ":t") or ("Chat #" .. bufnr)
                            table.insert(entries, { bufnr = bufnr, title = title })
                        end
                    end

                    if #entries == 0 then
                        vim.notify("No open CodeCompanion chats", vim.log.levels.INFO)
                        return
                    end

                    pickers.new({}, {
                        prompt_title = "CodeCompanion Open Chats",
                        finder = finders.new_table({
                            results = entries,
                            entry_maker = function(entry)
                                return {
                                    value = entry,
                                    display = string.format("[%d] %s", entry.bufnr, entry.title),
                                    ordinal = entry.title .. " " .. tostring(entry.bufnr),
                                }
                            end,
                        }),
                        sorter = conf.generic_sorter({}),
                        attach_mappings = function(prompt_bufnr)
                            actions.select_default:replace(function()
                                actions.close(prompt_bufnr)
                                local selection = action_state.get_selected_entry()
                                if not selection then
                                    return
                                end
                                local bufnr = selection.value.bufnr
                                local chat = cc.buf_get_chat(bufnr)
                                if chat and chat.ui and chat.ui.open then
                                    chat.ui:open()
                                else
                                    vim.api.nvim_set_current_buf(bufnr)
                                end
                            end)
                            return true
                        end,
                    }):find()
                end,
                mode = "n",
                desc = "CodeCompanion Open Chats",
            },
            {
                "<leader>fas",
                function()
                    require("pi_sessions").open()
                end,
                mode = "n",
                desc = "Pi Sessions",
            },
        },
        config = function(_, opts)
            require("codecompanion").setup(opts)

            -- pi-acp は ACP の configOptions で未設定の description に JSON の null（vim.NIL）を返すため、
            -- `/acp_session_options` の文字列連結でエラーになるのを防ぐために vim.NIL を除去する。
            local acp = require("codecompanion.acp")
            if not acp._pi_strip_nil_patched then
                acp._pi_strip_nil_patched = true
                local orig_apply = acp._apply_config_options
                local function strip_vim_nil(t)
                    if type(t) ~= "table" then
                        return t
                    end
                    for k, v in pairs(t) do
                        if v == vim.NIL then
                            t[k] = nil
                        elseif type(v) == "table" then
                            strip_vim_nil(v)
                        end
                    end
                    return t
                end
                acp._apply_config_options = function(self, config_options)
                    return orig_apply(self, strip_vim_nil(config_options))
                end
            end
        end,
        opts = {
            opts = {
                language = "Japanese",
            },
            display = {
                chat = {
                    token_count = require("pi_usage").format,
                    title = {
                        position = "winbar",
                        text = {
                            -- 右上の winbar に model/effort と累計トークン・コストを表示する
                            winbar = require("pi_usage").format_winbar,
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
                            conceallevel = 2,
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
            interactions = {
                chat = {
                    adapter = "pi",
                    slash_commands = {
                        -- /acp_session_options を Pi に送信せずローカルで開くためのキーマップ
                        ["acp_session_options"] = {
                            keymaps = {
                                modes = { n = "gO" },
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
