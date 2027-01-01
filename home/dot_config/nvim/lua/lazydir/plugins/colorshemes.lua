local spec = {
    {
        "ellisonleao/gruvbox.nvim",
        lazy = true,
        opts = {
            bold = false,
            contrast = "soft",
            invert_selection = false,
            transparent_mode = false,
        },
    },
    { "rebelot/kanagawa.nvim", lazy = true },
    { "folke/tokyonight.nvim", lazy = false, priority = 1000 },
    { "w0ng/vim-hybrid", lazy = true },
    { "cocopon/iceberg.vim", lazy = true },
    { "tomasr/molokai", lazy = true },
    { "altercation/vim-colors-solarized", lazy = true },
    { "scottmckendry/cyberdream.nvim", lazy = true, opts = { transparent = false } },
}
return spec
