return {
    {
        "nabehan/skk.nvim",
        commit = "d3dd0a3857dc7f95156ab9e7c9d4d89ce1f300a7",
        dependencies = { "saghen/blink.cmp" },
        opts = function()
            return {
                buffer_enter_key = "<C-j>",
                cmdline_enter_key = "<F6>", -- Keep <C-j> for command history.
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
            local capture = require("skk.capture")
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

            vim.keymap.set({ "i", "c" }, "?", function()
                if capture.get_mode() == "hira" and not henkan.is_active() then
                    return "？"
                end
                return "?"
            end, { expr = true, desc = "Full-width question mark in SKK hiragana mode" })

            local llm_ime = require("llm_ime")
            vim.keymap.set({ "n", "x" }, "<leader>tj", function()
                llm_ime.convert("ja")
            end, { desc = "LLM IME: Convert to Japanese" })
            vim.keymap.set({ "n", "x" }, "<leader>te", function()
                llm_ime.convert("en")
            end, { desc = "LLM IME: Convert to English" })
            vim.api.nvim_create_user_command("LlmImeJa", function()
                llm_ime.convert("ja")
            end, { range = true, desc = "Convert line/selection to Japanese" })
            vim.api.nvim_create_user_command("LlmImeEn", function()
                llm_ime.convert("en")
            end, { range = true, desc = "Convert line/selection to English" })
        end,
    },
}
