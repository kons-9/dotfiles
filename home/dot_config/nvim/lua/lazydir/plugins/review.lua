local review_root = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins")

local function local_dir(name)
    return vim.fs.joinpath(review_root, name)
end

local function dir_exists(name)
    return vim.fn.isdirectory(local_dir(name)) == 1
end

return {
    {
        dir = local_dir("workspace.nvim"),
        name = "workspace.nvim",
        cond = function()
            return dir_exists("workspace.nvim")
        end,
        cmd = { "WorkspaceLoad", "WorkspaceClear", "WorkspaceInfo", "WorkspaceSelect" },
        opts = {},
    },
    {
        dir = local_dir("ai-review.nvim"),
        name = "ai-review.nvim",
        cond = function()
            return dir_exists("ai-review.nvim")
        end,
        dependencies = { "workspace.nvim", "folke/snacks.nvim" },
        cmd = {
            "AiReview",
            "AiReviewSnapshot",
            "AiReviewSnapshots",
            "AiReviewBaseHead",
            "AiReviewUndoFile",
            "AiReviewUndoAll",
            "AiReviewToggleReviewed",
        },
        event = "User WorkspaceChanged",
        opts = {
            auto_refresh = false,
            picker_keys = {
                input = {
                    ["u"] = { "undo_file", mode = { "n" }, desc = "Undo file" },
                    ["<M-u>"] = { "undo_file", mode = { "n", "i" }, desc = "Undo file" },
                    ["r"] = { "toggle_reviewed", mode = { "n" }, desc = "Toggle reviewed" },
                    ["<M-r>"] = { "toggle_reviewed", mode = { "n", "i" }, desc = "Toggle reviewed" },
                },
                list = {
                    ["u"] = { "undo_file", desc = "Undo file" },
                    ["<M-u>"] = { "undo_file", desc = "Undo file" },
                    ["r"] = { "toggle_reviewed", desc = "Toggle reviewed" },
                    ["<M-r>"] = { "toggle_reviewed", desc = "Toggle reviewed" },
                },
            },
        },
    },
    {
        dir = local_dir("pr-review.nvim"),
        name = "pr-review.nvim",
        cond = function()
            return dir_exists("pr-review.nvim")
        end,
        dependencies = { "workspace.nvim", "folke/snacks.nvim" },
        cmd = {
            "PrReview",
            "PrReviewList",
            "PrReviewFiles",
            "PrReviewCleanup",
            "PrReviewToggleReadonly",
            "PrReviewComment",
        },
        opts = {},
    },
}
