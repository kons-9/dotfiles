local wezterm = require 'wezterm'

local M = {}

function M.apply_config(config)
    config.default_prog = { 'powershell.exe', '-NoLogo' }
end

function M.local_dir()
    local root = os.getenv('LOCALAPPDATA') or (wezterm.home_dir .. '/AppData/Local')
    return root .. '/wezterm/local'
end

local function quote_ps(value)
    return "'" .. tostring(value):gsub("'", "''") .. "'"
end

function M.script_args(name, args)
    local argv = {
        'powershell.exe', '-NoLogo', '-File',
        wezterm.config_dir .. '/tools/' .. name .. '.ps1',
    }
    for _, arg in ipairs(args or {}) do
        argv[#argv + 1] = tostring(arg)
    end
    return argv
end

function M.script_command(name, args)
    local parts = { '&', quote_ps(wezterm.config_dir .. '/tools/' .. name .. '.ps1') }
    for _, arg in ipairs(args or {}) do
        parts[#parts + 1] = quote_ps(arg)
    end
    return table.concat(parts, ' ') .. '\r'
end

return M
