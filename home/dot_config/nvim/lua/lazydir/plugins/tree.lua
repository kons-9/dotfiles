local function git_ignored_names(dir)
    local ignored = {}
    local scan = vim.uv.fs_scandir(dir)
    if not scan then
        return ignored
    end

    local paths = {}
    while true do
        local name = vim.uv.fs_scandir_next(scan)
        if not name then
            break
        end
        if name:sub(1, 1) ~= "." then
            paths[#paths + 1] = "./" .. name
        end
    end
    if #paths == 0 then
        return ignored
    end

    -- Check only direct children, including empty directories, without treating tracked paths as ignored.
    local ok, process = pcall(vim.system, { "git", "check-ignore", "-z", "--stdin" }, {
        cwd = dir,
        stdin = table.concat(paths, "\0") .. "\0",
    })
    if ok then
        local result = process:wait()
        if result.code == 0 then
            for path in vim.gsplit(result.stdout, "\0", { plain = true, trimempty = true }) do
                ignored[path:sub(3)] = true
            end
        end
    end
    return ignored
end

return {
    {
        "stevearc/oil.nvim",
        dependencies = { "nvim-tree/nvim-web-devicons" },
        config = function()
            local oil = require("oil")
            local list_url = require("oil.cache").list_url
            local is_windows = vim.fn.has("win32") == 1
            -- Oil replaces the listing on a refetch; keep the same results for rendering and saving edits.
            local ignored_by_listing = setmetatable({}, { __mode = "k" })

            oil.setup({
                view_options = {
                    is_hidden_file = function(name, bufnr)
                        if name:sub(1, 1) == "." then
                            return true
                        end
                        local url = vim.api.nvim_buf_get_name(bufnr)
                        -- Oil's Windows drive list has no filesystem directory.
                        if is_windows and url == "oil:///" then
                            return false
                        end
                        local listing = list_url(url)
                        local ignored = ignored_by_listing[listing]
                        if not ignored then
                            local dir = oil.get_current_dir(bufnr)
                            ignored = dir and git_ignored_names(dir) or {}
                            ignored_by_listing[listing] = ignored
                        end
                        return ignored[name] == true
                    end,
                },
                float = {
                    -- Padding around the floating window
                    padding = 2,
                    max_width = 0,
                    max_height = 0,
                    border = "rounded",
                    win_options = {
                        winblend = 0,
                    },
                    -- This is the config that will be passed to nvim_open_win.
                    -- Change values here to customize the layout
                    override = function(conf)
                        return conf
                    end,
                },
            })
            vim.keymap.set("n", "<leader>tt", "<cmd>lua require('oil').open()<CR>", { desc = "Open oil", silent = true })
            vim.keymap.set("n", "<leader>tf", "<cmd>lua require('oil').toggle_float()<CR>",
                { desc = "Open float oil", silent = true })
        end,
    },
    {
        "folke/snacks.nvim",
        priority = 1000,
        lazy = false,
        opts = {
            explorer = {
                enabled = true,
                replace_netrw = false,
            },
            picker = {
                enabled = true,
            },
        },
        keys = {
            {
                "<leader>ts",
                function()
                    Snacks.explorer()
                end,
                desc = "Snacks Explorer",
            },
        },
    },
}
