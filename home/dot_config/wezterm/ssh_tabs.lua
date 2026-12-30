local wezterm = require 'wezterm'
local platform = require 'platform'

local M = {}

M.HOST_PATTERN = "^[%w%.%-%_@:]+$"

function M.validate_host(host)
    assert(type(host) == "string" and host:match(M.HOST_PATTERN), "Invalid SSH host: " .. tostring(host))
    return host
end

function M.sanitize_session(name)
    if type(name) ~= "string" then
        return "main"
    end
    local clean = name:gsub("[^%w_%-]", "_")
    return clean ~= "" and clean or "main"
end

function M.read_state(user_vars)
    if not user_vars then
        return {}
    end
    local state
    if user_vars.GOTO_SSH == "1" then
        state = "connected"
    elseif user_vars.GOTO_SSH == "disconnected" then
        state = "disconnected"
    end
    local host = user_vars.GOTO_SSH_HOST
    return {
        state = state,
        host = (host and host ~= "") and host or nil,
    }
end

function M.badge(user_vars)
    local info = M.read_state(user_vars)
    if info.state == "connected" then
        return "ssh:", "#edc77a"
    elseif info.state == "disconnected" then
        return "ssh!:", "#e06c75"
    end
    return nil, nil
end

function M.reconnect_pane(pane)
    pane:send_text("r")
end

function M.connect_existing_pane(pane, host, session)
    M.validate_host(host)
    pane:send_text(platform.script_command("ssh_tab", { host, M.sanitize_session(session) }))
end

function M.spawn_tab(mux, host, session)
    M.validate_host(host)
    return mux:spawn_tab {
        domain = "DefaultDomain",
        args = platform.script_args("ssh_tab", { host, M.sanitize_session(session) }),
    }
end

M.reconnect_all = wezterm.action_callback(function(window, _)
    local count = 0
    for _, tab in ipairs(window:mux_window():tabs()) do
        for _, pane in ipairs(tab:panes()) do
            if M.read_state(pane:get_user_vars()).state == "disconnected" then
                M.reconnect_pane(pane)
                count = count + 1
            end
        end
    end
    if count > 0 then
        window:toast_notification("SSH reconnect", string.format("Reconnecting %d pane(s)", count), nil, 2500)
    end
end)

return M
