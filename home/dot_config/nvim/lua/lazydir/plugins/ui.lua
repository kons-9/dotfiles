local spec = {
    {
        "nvim-lualine/lualine.nvim",
        opts = {
            options = {
                theme = "iceberg_dark",
                globalstatus = true,
                -- SKK mode switches can leave the cursor and Neovim mode unchanged.
                refresh = { statusline = 200 },
            },
            sections = {
                lualine_a = {
                    "mode",
                    function()
                        local skk = package.loaded["skk.capture"]
                        return skk and skk.mode_label() or ""
                    end,
                },
                lualine_b = { "filename", "branch", "diagnostics" },
                lualine_c = { "os.date('%y/%m/%d %H:%M:%S')" },
                lualine_x = { "encoding", "fileformat" },
                lualine_y = { "filetype", "progress" },
                lualine_z = {
                    "location",
                },
            },
            inactive_sections = {
                lualine_a = { "filename" },
                lualine_b = {},
                lualine_c = {},
                lualine_x = {},
                lualine_y = {},
                lualine_z = { "location" },
            },
            tabline = {},
            extensions = {},
        },
    },
    {
        "lukas-reineke/indent-blankline.nvim",
        main = "ibl",
        event = { "BufReadPost", "BufNewFile" },
        opts = {},
    },
}
return spec
