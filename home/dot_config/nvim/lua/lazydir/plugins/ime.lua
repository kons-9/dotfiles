return {
    {
        "nabehan/skk.nvim",
        commit = "d3dd0a3857dc7f95156ab9e7c9d4d89ce1f300a7",
        event = { "InsertEnter", "CmdlineEnter" },
        dependencies = { "saghen/blink.cmp" },
        opts = function()
            return {
                buffer_enter_key = "<C-j>",
                user_dictionary = vim.fs.joinpath(vim.fn.stdpath("data"), "skk", "SKK-JISYO.user"),
                dictionaries = {
                    { path = vim.fs.joinpath(vim.fn.stdpath("config"), "skk", "SKK-JISYO.L"), encoding = "euc-jp" },
                },
                on_dictionary_loaded = function(path, ok, err)
                    if not ok then
                        vim.notify("SKK dictionary: " .. path .. ": " .. tostring(err), vim.log.levels.WARN)
                    end
                end,
            }
        end,
        config = function(_, opts)
            local henkan = require("skk.henkan.state")

            require("skk").setup(opts)

            -- 候補なし・候補末尾超過時に単語登録UI (vim.fn.input) を開かない
            local orig_trigger = henkan._trigger_registration
            local get_fallback
            if type(orig_trigger) == "function" then
                for i = 1, 20 do
                    local name, val = debug.getupvalue(orig_trigger, i)
                    if not name then
                        break
                    end
                    if name == "current_fallback_text" and type(val) == "function" then
                        get_fallback = val
                        break
                    end
                end
            end

            henkan._fallback_no_candidates = function()
                local text = (get_fallback and get_fallback()) or henkan.current_reading() or ""
                henkan.confirm_text(text)
            end
            henkan._trigger_registration = function() end
            -- コマンドラインの <C-j> は履歴移動（keymapping.lua）を優先する
            vim.keymap.set("c", "<C-j>", "<C-n>", { silent = true, desc = "command history down" })
        end,
    },
    {
        dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "llm-ime.nvim"),
        name = "llm-ime.nvim",
        cmd = { "LlmImeJa", "LlmImeEn" },
        keys = {
            {
                "<leader>tj",
                function()
                    require("llm_ime").convert("ja")
                end,
                mode = { "n", "x" },
                desc = "LLM IME: Convert to Japanese",
            },
            {
                "<leader>te",
                function()
                    require("llm_ime").convert("en")
                end,
                mode = { "n", "x" },
                desc = "LLM IME: Convert to English",
            },
        },
        opts = {
            model = vim.env.NVIM_IME_LLM_MODEL or "claude-haiku-5.5",
        },
    },
}
