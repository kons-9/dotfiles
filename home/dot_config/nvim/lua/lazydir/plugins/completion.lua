-- blink.cmp
local spec = {
    {
        "saghen/blink.cmp",
        version = "1.*",
        event = "VeryLazy",
        opts = {
            keymap = {
                preset = "none",
                ["<C-Space>"] = { "show", "show_documentation", "hide_documentation" },
                ["<C-e>"] = { "hide", "fallback" },
                ["<CR>"] = { "accept", "fallback" },
                ["<C-p>"] = { "select_prev", "fallback" },
                ["<C-n>"] = { "select_next", "fallback" },
                ["<C-b>"] = { "scroll_documentation_up", "fallback" },
                ["<C-f>"] = { "scroll_documentation_down", "fallback" },
            },
            completion = {
                trigger = {
                    show_on_blocked_trigger_characters = function()
                        if vim.tbl_contains({ "codecompanion", "codecompanion_chat_input" }, vim.bo.filetype) then
                            return { "\n", "\t" }
                        end
                        return { " ", "\n", "\t" }
                    end,
                },
                list = {
                    selection = { preselect = false, auto_insert = true },
                },
                menu = { border = "rounded" },
                documentation = {
                    auto_show = true,
                    window = { border = "rounded" },
                },
            },
            sources = {
                default = { "lsp", "path", "snippets", "buffer" },
            },
            cmdline = {
                enabled = true,
                keymap = {
                    preset = "inherit",
                    ["<Tab>"] = { "show_and_insert_or_accept_single", "select_next" },
                    ["<S-Tab>"] = { "select_prev", "fallback" },
                    ["<CR>"] = { "accept_and_enter", "fallback" },
                },
                completion = {
                    list = {
                        selection = { preselect = false, auto_insert = true },
                    },
                    menu = { auto_show = true },
                },
            },
            fuzzy = {
                implementation = "prefer_rust_with_warning",
            },
        },
    },
}
return spec
