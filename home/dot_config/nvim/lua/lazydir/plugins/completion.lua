-- blink.cmp
-- blink.cmp runs keymap callbacks inside an expr/textlock context where
-- skk.nvim cannot mutate candidate UI/buffer state directly, so candidate
-- focus updates are deferred via vim.schedule during the SKK "select" phase.
local function skk_select_step(method)
    return function()
        local henkan = package.loaded["skk.henkan.state"]
        if henkan and henkan.get_phase() == "select" then
            vim.schedule(henkan[method])
            return true
        end
    end
end

local spec = {
    {
        "saghen/blink.cmp",
        version = "1.*",
        event = { "InsertEnter", "CmdlineEnter" },
        opts = {
            keymap = {
                preset = "none",
                ["<C-Space>"] = { "show", "show_documentation", "hide_documentation" },
                ["<C-e>"] = { "hide", "fallback" },
                ["<CR>"] = { "accept", "fallback" },
                ["<C-p>"] = { skk_select_step("focus_prev"), "select_prev", "fallback" },
                ["<C-n>"] = { skk_select_step("focus_next"), "select_next", "fallback" },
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
                per_filetype = { chat_preview_input = { "chat_preview" } },
                providers = {
                    chat_preview = { name = "Chat Preview", module = "agent_chat.integrations.blink" },
                },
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
                    -- Keep the popup from opening and closing while typing commands.
                    menu = { auto_show = false },
                },
            },
            fuzzy = {
                implementation = "prefer_rust_with_warning",
            },
        },
    },
}
return spec
