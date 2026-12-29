local wezterm = require 'wezterm'
local act = wezterm.action

local function merge(config)
    config.leader = { key = "b", mods = "CTRL", timeout_milliseconds = 2000 }
    config.keys = {
        { key = "v", mods = "CMD",        action = act.PasteFrom 'Clipboard' },
        { key = "c", mods = "CMD",        action = act.CopyTo 'Clipboard' },
        { key = "t", mods = "SHIFT|CTRL", action = act.SpawnTab "DefaultDomain" },
        { key = "w", mods = "SHIFT|CTRL", action = act.CloseCurrentTab { confirm = false } },
        { key = "v", mods = "SHIFT|CTRL", action = act.PasteFrom 'Clipboard' },
        { key = "c", mods = "SHIFT|CTRL", action = act.CopyTo 'Clipboard' },
        { key = "l", mods = "SHIFT|CTRL", action = act.ActivateTabRelative(1) },
        { key = "h", mods = "SHIFT|CTRL", action = act.ActivateTabRelative(-1) },
        { key = "Backspace", mods = "SHIFT", action = act.ActivateTabRelative(-1) },
    }

    local commands = {
        { "i", "Command palette", act.ActivateCommandPalette },
        { "c", "New tab", act.SpawnTab "DefaultDomain" },
        { "p", "Previous tab", act.ActivateTabRelative(-1) },
        { "n", "Next tab", act.ActivateTabRelative(1) },
        { ",", "Rename tab", act.PromptInputLine {
            description = "Tab name (empty to use folder name)",
            action = wezterm.action_callback(function(window, _, line)
                if line ~= nil then
                    window:active_tab():set_title(line)
                end
            end),
        } },
        { "w", "Choose tab", act.ShowTabNavigator },
        { "l", "Last active tab (tmux)", act.ActivateLastTab },
        { "%", "Split left/right", act.SplitHorizontal { domain = "CurrentPaneDomain" } },
        { '"', "Split top/bottom", act.SplitVertical { domain = "CurrentPaneDomain" } },
        { "LeftArrow", "Focus left pane", act.ActivatePaneDirection "Left" },
        { "DownArrow", "Focus pane below", act.ActivatePaneDirection "Down" },
        { "UpArrow", "Focus pane above", act.ActivatePaneDirection "Up" },
        { "RightArrow", "Focus right pane", act.ActivatePaneDirection "Right" },
        { "o", "Focus next pane", act.ActivatePaneDirection "Next" },
        { "z", "Toggle pane zoom", act.TogglePaneZoomState },
        { "x", "Close pane", act.CloseCurrentPane { confirm = true } },
        { "&", "Close tab", act.CloseCurrentTab { confirm = true } },
        { "[", "Enter copy mode", act.ActivateCopyMode },
        { "]", "Paste clipboard", act.PasteFrom "Clipboard" },
    }
    local choices, actions = {}, {}
    local shifted = { ['%'] = true, ['"'] = true, ['&'] = true }
    for _, command in ipairs(commands) do
        local key, label, action = command[1], command[2], command[3]
        table.insert(config.keys, { key = key, mods = "LEADER", action = action })
        if shifted[key] then
            table.insert(config.keys, { key = key, mods = "LEADER|SHIFT", action = action })
        end
        table.insert(choices, { id = key, label = key .. "  ·  " .. label })
        actions[key] = action
    end

    local cheat_sheet = act.InputSelector {
        title = "tmux-style shortcuts (Ctrl+B)",
        choices = choices,
        fuzzy = true,
        action = wezterm.action_callback(function(window, pane, id)
            if id and actions[id] then
                window:perform_action(actions[id], pane)
            end
        end),
    }
    table.insert(config.keys, { key = "?", mods = "LEADER", action = cheat_sheet })
    table.insert(config.keys, { key = "?", mods = "LEADER|SHIFT", action = cheat_sheet })
    table.insert(config.keys, { key = "b", mods = "LEADER|CTRL", action = cheat_sheet })

    config.disable_default_key_bindings = true
    config.use_dead_keys = false
end

return {
    merge = merge
}
