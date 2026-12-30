local wezterm = require 'wezterm'

local M = {}

function M.apply_config(config)
    if wezterm.target_triple:find('darwin') then
        config.native_macos_fullscreen_mode = false
    else
        config.enable_wayland = false
        config.default_prog = { 'zsh', '-l' }
    end
end

function M.local_dir()
    local root = os.getenv('XDG_CONFIG_HOME') or (wezterm.home_dir .. '/.config')
    return root .. '/wezterm-local'
end

local function quote_sh(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

function M.script_args(name, args)
    local argv = { 'sh', wezterm.config_dir .. '/tools/' .. name .. '.sh' }
    for _, arg in ipairs(args or {}) do
        argv[#argv + 1] = tostring(arg)
    end
    return argv
end

function M.script_command(name, args)
    local parts = { 'sh', quote_sh(wezterm.config_dir .. '/tools/' .. name .. '.sh') }
    for _, arg in ipairs(args or {}) do
        parts[#parts + 1] = quote_sh(arg)
    end
    return table.concat(parts, ' ') .. '\r'
end

return M
