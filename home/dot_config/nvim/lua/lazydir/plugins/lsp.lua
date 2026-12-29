local augroup = vim.api.nvim_create_augroup("UserLspConfig", {})
vim.api.nvim_create_autocmd("LspAttach", {
    group = augroup,
    callback = function(ev)
        local opts = function(config)
            config.silent = true
            config.noremap = true
            config.buffer = ev.buf
            return config
        end
        utils.keymap("n", "gD", vim.lsp.buf.declaration, opts({ desc = "Go to declaration" }))
        utils.keymap("n", "gd", vim.lsp.buf.definition, opts({ desc = "Go to definition" }))
        utils.keymap("n", "gi", vim.lsp.buf.implementation, opts({ desc = "Go to implementation" }))
        utils.keymap("n", "gr", vim.lsp.buf.references, opts({ desc = "Go to references" }))
        utils.keymap("n", "gt", vim.lsp.buf.type_definition, opts({ desc = "Go to type definition" }))

        utils.keymap("n", "K", vim.lsp.buf.hover, opts({ desc = "Show hover" }))
        utils.keymap("n", "<C-k>", vim.lsp.buf.signature_help, opts({ desc = "Show signature help" }))

        utils.keymap("n", "<leader>wa", vim.lsp.buf.add_workspace_folder, opts({ desc = "Add workspace folder" }))
        utils.keymap("n", "<leader>wr", vim.lsp.buf.remove_workspace_folder, opts({ desc = "Remove workspace folder" }))
        utils.keymap("n", "<leader>wl", function()
            print(vim.inspect(vim.lsp.buf.list_workspace_folders()))
        end, opts({ desc = "List workspace folders" }))

        utils.keymap("n", "<leader>lr", vim.lsp.buf.rename, opts({ desc = "Rename" }))
        utils.keymap("n", "<leader>la", vim.lsp.buf.code_action, opts({ desc = "Code action" }))
        utils.keymap("n", "<leader>lf", vim.lsp.buf.format, opts({ desc = "Format" }))
    end,
})

local spec = {
    {
        "neovim/nvim-lspconfig",
        dependencies = { "williamboman/mason.nvim" },
    },
    {
        "williamboman/mason.nvim",
        dependencies = { "neovim/nvim-lspconfig", "williamboman/mason-lspconfig.nvim" },
        build = ":MasonUpdate",
        config = function()
            local lsps = {
                { "ts_ls",         {} },
                { "lua_ls", {
                    settings = {
                        Lua = {
                            runtime = {
                                version = "LuaJIT",
                            },
                            diagnostics = {
                                globals = { "vim", "hs" },
                            },
                            workspace = {
                                library = vim.api.nvim_get_runtime_file("", true),
                                checkThirdParty = false,
                            },
                            telemetry = {
                                enable = false,
                            },
                            format = {
                                enable = true,
                                defaultConfig = {
                                    indent_style = "space",
                                    indent_size = "4",
                                    tab_width = "4",
                                },
                            },
                        },
                    },
                } },
                { "rust_analyzer", {} },
                { "clangd", {
                    root_dir = function(bufnr, on_dir)
                        local root = vim.fs.root(bufnr, { ".clangd", "compile_commands.json" })
                            or vim.fs.root(bufnr, { ".clang-tidy", ".clang-format", "compile_flags.txt", ".git" })
                        if root then
                            on_dir(root)
                        end
                    end,
                    cmd = function(dispatchers, config)
                        local root = config.root_dir
                        local cmd = { "clangd" }
                        local has_idx = false
                        local use_bg_index = true
                        if root then
                            if vim.uv.fs_stat(root .. "/compile_commands.json") then
                                table.insert(cmd, "--compile-commands-dir=" .. root)
                            end
                            local idx = root .. "/.cache/project.idx"
                            if vim.uv.fs_stat(idx) then
                                has_idx = true
                                table.insert(cmd, "--index-file=" .. idx)
                            end
                            local meta_path = root .. "/.cache/lsp_index_meta.json"
                            local meta_file = io.open(meta_path, "r")
                            if meta_file then
                                local ok, meta = pcall(vim.json.decode, meta_file:read("*a"))
                                meta_file:close()
                                if ok and type(meta) == "table" and has_idx then
                                    local dyn = meta.dynamic_repos
                                    if type(dyn) == "table" and #dyn == 0 then
                                        use_bg_index = false
                                    end
                                end
                            end
                        end
                        table.insert(cmd, use_bg_index and "--background-index=true" or "--background-index=false")
                        return vim.lsp.rpc.start(cmd, dispatchers, { cwd = config.cmd_cwd or root })
                    end,
                    init_options = {
                        clangdFileStatus = true,
                    },
                } },
                { "verible", {
                    cmd = {
                        "verible-verilog-ls",
                        "--indentation_spaces=4", "--column_limit=100", "--rules_config_search",
                        -- "--port_declarations_indentation=indent", "--formal_parameters_indentation=indent",
                        -- "--expand_coverpoints",
                    }
                } },
            }

            local names_of_servers = {}
            for _, lsp in ipairs(lsps) do
                names_of_servers[#names_of_servers + 1] = lsp[1]
            end

            require("mason").setup()
            require("mason-lspconfig").setup {
                automatic_installation = true,
                ensure_installed = names_of_servers,
            }

            for _, lsp in ipairs(lsps) do
                vim.lsp.config(lsp[1], lsp[2])
            end
            vim.lsp.enable(names_of_servers)

            vim.api.nvim_create_autocmd('LspAttach', {
                group = vim.api.nvim_create_augroup('my.lsp', {}),
                callback = function(args)
                    local client = assert(vim.lsp.get_client_by_id(args.data.client_id))
                    -- Auto-format ("lint") on save.
                    -- Usually not needed if server supports "textDocument/willSaveWaitUntil".
                    if not client:supports_method('textDocument/willSaveWaitUntil')
                        and client:supports_method('textDocument/formatting') then
                        vim.api.nvim_create_autocmd('BufWritePre', {
                            group = vim.api.nvim_create_augroup('my.lsp', { clear = false }),
                            buffer = args.buf,
                            callback = function()
                                vim.lsp.buf.format({ bufnr = args.buf, id = client.id, timeout_ms = 1000 })
                            end,
                        })
                    end
                end,
            })

            vim.api.nvim_set_hl(0, "@lsp.type.comment.cpp", { link = "Comment" })
        end,
        keys = {
        },
    },
}
return spec
