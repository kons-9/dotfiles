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
            local always_henkan = true

            -- Register before skk.setup() so lowercase letters in hiragana mode
            -- enter ▽ conversion directly, while keeping l (ascii) and q (kata).
            vim.on_key(function(key)
                if not always_henkan or #key ~= 1 then
                    return
                end
                local m = vim.api.nvim_get_mode().mode
                if m:sub(1, 1) ~= "i" and m:sub(1, 1) ~= "c" then
                    return
                end
                if capture.get_mode() ~= "hira" or henkan.is_active() then
                    return
                end
                if key:match("^[a-z]$") and key ~= "l" and key ~= "q" then
                    henkan.start_midashi("hira", "")
                end
            end, vim.api.nvim_create_namespace("skk_always_henkan"))

            require("skk").setup(opts)

            vim.api.nvim_create_user_command("SkkAlwaysHenkan", function()
                always_henkan = not always_henkan
                vim.notify("SKK always-henkan: " .. (always_henkan and "ON" or "OFF"))
            end, { desc = "Toggle always-start-conversion in SKK hiragana mode" })

            vim.keymap.set({ "i", "c" }, "?", function()
                if capture.get_mode() == "hira" and not henkan.is_active() then
                    return "？"
                end
                return "?"
            end, { expr = true, desc = "Full-width question mark in SKK hiragana mode" })
        end,
    },
}
