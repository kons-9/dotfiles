-- Public facade for os-wrapper.nvim.
local path_core = require("os_wrapper.core.path")
local env = require("os_wrapper.env")
local fs = require("os_wrapper.fs")
local proc = require("os_wrapper.proc")

local M = {
    env = env,
    fs = fs,
    proc = proc,
    path = setmetatable({
        key = function(p)
            return path_core.key(p, env.is_windows())
        end,
        shorten_home = function(p)
            return path_core.shorten_home(p, env.home(), env.is_windows())
        end,
    }, { __index = path_core }),
}

function M.setup() end

return M
