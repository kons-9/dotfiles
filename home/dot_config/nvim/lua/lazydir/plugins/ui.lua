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
    {
        "j-hui/fidget.nvim",
        event = "LspAttach",
        opts = {},
    },
    {
        "akinsho/bufferline.nvim",
        dependencies = {
            "nvim-tree/nvim-web-devicons",
        },
        config = function()
            local bufferline = require("bufferline")
            bufferline.setup({
                options = {
                    style_preset = {
                        bufferline.style_preset.no_italic
                    },
                    diagnostics = "nvim_lsp",
                    diagnostics_indicator = function(count, level, diagnostics_dict, context)
                        local icon = level:match("error") and " " or " "
                        return " " .. icon .. count
                    end,
                    indicator = {
                        style = 'underline',
                    },
                },
            })
        end,
    },
}
return spec
