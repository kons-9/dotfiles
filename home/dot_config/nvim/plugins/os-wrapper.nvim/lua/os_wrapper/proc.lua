-- Thin cross-platform subprocess wrapper around vim.system.
local path_core = require("os_wrapper.core.path")

local M = {}

local function normalize_result(res, text_mode)
    local stdout = res.stdout or ""
    local stderr = res.stderr or ""
    if text_mode ~= false then
        stdout = path_core.strip_crlf(stdout)
        stderr = path_core.strip_crlf(stderr)
    end
    return {
        code = res.code or -1,
        signal = res.signal or 0,
        ok = (res.code == 0),
        stdout = stdout,
        stderr = stderr,
    }
end

local function build_sys_opts(opts)
    opts = opts or {}
    return {
        cwd = opts.cwd,
        env = opts.env,
        stdin = opts.stdin,
        text = opts.text ~= false,
        timeout = opts.timeout,
    }
end

function M.run_sync(cmd, opts)
    local sys_opts = build_sys_opts(opts)
    local ok, obj = pcall(vim.system, cmd, sys_opts)
    if not ok then
        return { code = -1, signal = 0, ok = false, stdout = "", stderr = tostring(obj) }
    end
    local res = obj:wait()
    return normalize_result(res, sys_opts.text)
end

function M.run_async(cmd, opts, cb)
    if type(opts) == "function" then
        cb, opts = opts, {}
    end
    local sys_opts = build_sys_opts(opts)
    local ok, obj = pcall(vim.system, cmd, sys_opts, function(res)
        local normalized = normalize_result(res, sys_opts.text)
        vim.schedule(function()
            if cb then
                cb(normalized)
            end
        end)
    end)
    if not ok then
        vim.schedule(function()
            if cb then
                cb({ code = -1, signal = 0, ok = false, stdout = "", stderr = tostring(obj) })
            end
        end)
        return nil
    end
    return obj
end

return M
