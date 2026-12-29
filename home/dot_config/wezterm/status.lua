local wezterm = require 'wezterm'

local order, sections = {}, {}

local function register(id, get)
    if not sections[id] then
        table.insert(order, id)
    end
    sections[id] = get
end

-- Use from a Lua event handler to push a value instead of polling a provider.
local function set(id, text, color)
    register(id, function() return text, color end)
end

local function load_local_hook()
    local path
    if wezterm.target_triple:find('windows') then
        local root = os.getenv('LOCALAPPDATA') or (wezterm.home_dir .. '/AppData/Local')
        path = root .. '/wezterm/local/status.lua'
    else
        local root = os.getenv('XDG_CONFIG_HOME') or (wezterm.home_dir .. '/.config')
        path = root .. '/wezterm-local/status.lua'
    end
    local file = io.open(path, 'rb')
    if not file then
        return
    end
    file:close()

    local ok, err = pcall(function()
        local setup = assert(loadfile(path))()
        assert(type(setup) == 'function', 'local status hook must return a function')
        setup { register = register, set = set }
    end)
    if not ok then
        wezterm.log_warn('Could not load optional status hook: ' .. tostring(err))
    end
end

local function merge(config)
    config.tab_bar_at_bottom = false
    config.hide_tab_bar_if_only_one_tab = false
    config.status_update_interval = 250

    register('leader', function(window)
        if window:leader_is_active() then
            return 'LEADER', '#edc77a'
        end
    end)

    load_local_hook()

    wezterm.on('update-status', function(window, pane)
        local items = {}
        for _, id in ipairs(order) do
            local text, color = sections[id](window, pane)
            if text and text ~= '' then
                if color then
                    table.insert(items, { Foreground = { Color = color } })
                end
                table.insert(items, { Text = '  ' .. text .. '  ' })
                if color then
                    table.insert(items, 'ResetAttributes')
                end
            end
        end
        window:set_right_status(#items > 0 and wezterm.format(items) or '')
    end)
end

return { merge = merge, register = register, set = set }
