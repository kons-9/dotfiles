-- OS & standard directory detection.
local path_core = require("os_wrapper.core.path")

local M = {}

local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local is_wsl = vim.fn.has("wsl") == 1
local is_mac = vim.fn.has("mac") == 1
local is_linux = (not is_win) and (not is_mac)

function M.is_windows()
    return is_win
end

function M.is_wsl()
    return is_wsl
end

function M.is_mac()
    return is_mac
end

function M.is_linux()
    return is_linux
end

function M.home()
    return path_core.normalize(vim.uv.os_homedir() or vim.env.HOME or vim.env.USERPROFILE or "")
end

function M.config_dir()
    return path_core.normalize(vim.fn.stdpath("config"))
end

function M.cache_dir()
    return path_core.normalize(vim.fn.stdpath("cache"))
end

function M.state_dir()
    return path_core.normalize(vim.fn.stdpath("state"))
end

function M.data_dir()
    return path_core.normalize(vim.fn.stdpath("data"))
end

function M.temp_dir()
    return path_core.normalize(vim.uv.os_tmpdir() or path_core.dirname(vim.fn.tempname()))
end

return M
