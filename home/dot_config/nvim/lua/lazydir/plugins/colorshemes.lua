local spec = {
    {
        "ellisonleao/gruvbox.nvim",
        priority = 1000,
        opts = {
            bold = false,
            contrast = "soft",
            invert_selection = false,
            transparent_mode = false,
        },
    },
    { "rebelot/kanagawa.nvim" },
    { "folke/tokyonight.nvim" },
    { "w0ng/vim-hybrid" },
    { "cocopon/iceberg.vim" },
    { "tomasr/molokai" },
    { "altercation/vim-colors-solarized" },
    { "scottmckendry/cyberdream.nvim", opts = { transparent = false } },
}
return spec
