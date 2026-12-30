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
            require("skk").setup(opts)
            local capture = require("skk.capture")
            local henkan = require("skk.henkan.state")
            vim.keymap.set({ "i", "c" }, "?", function()
                if capture.get_mode() == "hira" and not henkan.is_active() then
                    return "？"
                end
                return "?"
            end, { expr = true, desc = "Full-width question mark in SKK hiragana mode" })
        end,
    },
}
