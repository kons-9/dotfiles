local function merge(config)
    local wezterm = require 'wezterm'
    local ssh_tabs = require 'ssh_tabs'
    local opacity = 1.0
    wezterm.on("format-window-title", function(tab, pane, tabs, panes, config)
        local index = ''
        if #tabs > 1 then
            index = string.format('[%d/%d] ', tab.tab_index + 1, #tabs)
        end
        local title = "nvim_wezterm: " .. pane.title .. index
        return title
    end)

    wezterm.on("format-tab-title",
        function(tab)
            local pane = tab.active_pane
            local title = tab.tab_title
            if title == '' then
                local cwd = pane.current_working_dir
                local path = cwd and cwd.file_path
                local folder = path and path:match('([^/\\]+)[/\\]*$')
                title = folder or (path ~= '' and path) or pane.title
            end
            local color = string.format('rgba(%d%% %d%% %d%% %f)', 0x1b, 0x1b, 0x20, opacity)

            if tab.is_active then
                color = string.format('rgba(%d%% %d%% %d%% %f)', 0x10, 0x10, 0x12, opacity)
            end

            local items = {
                { Background = { Color = color } },
                { Attribute = { Underline = 'Single' } },
            }
            local badge_text, badge_color = ssh_tabs.badge(pane.user_vars)
            if badge_text then
                table.insert(items, { Foreground = { Color = badge_color } })
                table.insert(items, { Text = badge_text })
                table.insert(items, 'ResetAttributes')
                table.insert(items, { Background = { Color = color } })
                table.insert(items, { Attribute = { Underline = 'Single' } })
            end
            table.insert(items, { Text = title })
            return items
        end
    )

    config.window_background_opacity = opacity
end
return {
    merge = merge
}
