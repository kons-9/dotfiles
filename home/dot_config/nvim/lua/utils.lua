local M = {}

function M.keymap(mode, key, result, opts, lazy_nvim)
    opts = vim.tbl_extend("force", {
        silent = true,
        nowait = false,
        expr = false,
        noremap = true,
    }, opts or {})

    if lazy_nvim == nil then
        vim.keymap.set(mode, key, result, opts)
    end

    -- return is for lazy.nvim
    return vim.tbl_extend("force", { key, result, mode = mode }, opts)
end

function M.is_windows()
    local uv = vim.uv or vim.loop
    return (uv.os_uname().sysname or ""):lower():find("windows", 1, true) ~= nil
end

function M.normalize_path(p)
    if type(p) ~= "string" or p == "" then
        return ""
    end
    local norm = vim.fs.normalize(p)
    return M.is_windows() and norm:lower() or norm
end

_G["utils"] = M
_G["g"] = vim.g
return M
