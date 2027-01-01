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

local cached_home
local cached_config_dir
local cached_cache_dir
local cached_state_dir
local cached_data_dir
local cached_temp_dir

function M.home()
    if cached_home == nil then
        cached_home = path_core.normalize(vim.uv.os_homedir() or vim.env.HOME or vim.env.USERPROFILE or "")
    end
    return cached_home
end

function M.config_dir()
    if cached_config_dir == nil then
        cached_config_dir = path_core.normalize(vim.fn.stdpath("config"))
    end
    return cached_config_dir
end

function M.cache_dir()
    if cached_cache_dir == nil then
        cached_cache_dir = path_core.normalize(vim.fn.stdpath("cache"))
    end
    return cached_cache_dir
end

function M.state_dir()
    if cached_state_dir == nil then
        cached_state_dir = path_core.normalize(vim.fn.stdpath("state"))
    end
    return cached_state_dir
end

function M.data_dir()
    if cached_data_dir == nil then
        cached_data_dir = path_core.normalize(vim.fn.stdpath("data"))
    end
    return cached_data_dir
end

function M.temp_dir()
    if cached_temp_dir == nil then
        cached_temp_dir = path_core.normalize(vim.uv.os_tmpdir() or path_core.dirname(vim.fn.tempname()))
    end
    return cached_temp_dir
end

return M
