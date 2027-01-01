local spec = {
    {
        "neovim/nvim-lspconfig",
        event = { "BufReadPre", "BufNewFile" },
        dependencies = { "williamboman/mason.nvim" },
        init = function()
            local augroup = vim.api.nvim_create_augroup("UserLspConfig", { clear = true })
            vim.api.nvim_create_autocmd("LspAttach", {
                group = augroup,
                callback = function(ev)
                    local function map(lhs, rhs, desc)
                        vim.keymap.set("n", lhs, rhs, { silent = true, buffer = ev.buf, desc = desc })
                    end
                    map("gD", vim.lsp.buf.declaration, "Go to declaration")
                    map("gd", vim.lsp.buf.definition, "Go to definition")
                    map("gi", vim.lsp.buf.implementation, "Go to implementation")
                    map("gr", vim.lsp.buf.references, "Go to references")
                    map("gt", vim.lsp.buf.type_definition, "Go to type definition")

                    map("K", vim.lsp.buf.hover, "Show hover")
                    map("<C-k>", vim.lsp.buf.signature_help, "Show signature help")

                    map("<leader>wa", vim.lsp.buf.add_workspace_folder, "Add workspace folder")
                    map("<leader>wr", vim.lsp.buf.remove_workspace_folder, "Remove workspace folder")
                    map("<leader>wl", function()
                        print(vim.inspect(vim.lsp.buf.list_workspace_folders()))
                    end, "List workspace folders")

                    map("<leader>lr", vim.lsp.buf.rename, "Rename")
                    map("<leader>la", vim.lsp.buf.code_action, "Code action")
                    map("<leader>lf", vim.lsp.buf.format, "Format")

                    local client = vim.lsp.get_client_by_id(ev.data.client_id)
                    if client
                        and not client:supports_method("textDocument/willSaveWaitUntil")
                        and client:supports_method("textDocument/formatting")
                    then
                        local format_group = vim.api.nvim_create_augroup("UserLspFormat", { clear = false })
                        vim.api.nvim_clear_autocmds({ group = format_group, buffer = ev.buf })
                        vim.api.nvim_create_autocmd("BufWritePre", {
                            group = format_group,
                            buffer = ev.buf,
                            callback = function()
                                vim.lsp.buf.format({ bufnr = ev.buf, id = client.id, timeout_ms = 1000 })
                            end,
                        })
                    end
                end,
            })
        end,
    },
    {
        "williamboman/mason.nvim",
        event = { "BufReadPre", "BufNewFile" },
        cmd = { "Mason", "LspInfo", "LspStart", "LspRestart" },
        dependencies = { "neovim/nvim-lspconfig", "williamboman/mason-lspconfig.nvim" },
        build = ":MasonUpdate",
        config = function()
            -- 個別設定は lua/lazydir/plugins/lsp/<server>.lua に配置
            local servers = { "ts_ls", "lua_ls", "rust_analyzer", "clangd", "verible" }

            require("mason").setup()
            require("mason-lspconfig").setup({
                automatic_installation = true,
                ensure_installed = servers,
            })

            for _, name in ipairs(servers) do
                if #vim.api.nvim_get_runtime_file("lua/lazydir/plugins/lsp/" .. name .. ".lua", false) > 0 then
                    local cfg = require("lazydir.plugins.lsp." .. name)
                    if type(cfg) == "table" then
                        vim.lsp.config(name, cfg)
                    end
                end
            end
            vim.lsp.enable(servers)
            vim.api.nvim_set_hl(0, "@lsp.type.comment.cpp", { link = "Comment" })
        end,
    },
}

return spec
