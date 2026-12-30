local wezterm = require 'wezterm'
local ssh_tabs = require 'ssh_tabs'

local act = wezterm.action
local editing = {}

local function make_temp_path()
    local path = assert(os.tmpname())
    -- On Windows, os.tmpname() can return a relative path like "\s1a2.1".
    if path:sub(1, 1) == "\\" or (not path:match("^/") and not path:match("^%a:")) then
        local temp_dir = os.getenv("TMPDIR") or os.getenv("TEMP") or os.getenv("TMP") or "."
        path = temp_dir:gsub("[/\\]+$", "") .. "/" .. assert(path:match("[^/\\]+$"))
    end
    return path
end

local function write_json(path, value)
    local file = assert(io.open(path, "wb"))
    local ok, err = file:write(wezterm.json_encode(value))
    file:close()
    assert(ok, err)
end

local function read_json(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local text = file:read("*a")
    file:close()
    return wezterm.json_parse(text)
end

local function snapshot_tabs(mux)
    local tabs, cursor = {}, 1
    for i, info in ipairs(mux:tabs_with_info()) do
        local tab = info.tab
        local active_pane = tab:active_pane()
        local title = tab:get_title()
        if title == "" then
            title = active_pane:get_title()
        end
        local ssh = ssh_tabs.read_state(active_pane:get_user_vars())
        tabs[i] = {
            id = tab:tab_id(),
            title = title:gsub("%c", " "),
            ssh = ssh.state,
            ssh_host = ssh.host,
        }
        if info.is_active then
            cursor = i
        end
    end
    return tabs, cursor
end

local function index_current_tabs(mux, original)
    local current = mux:tabs_with_info()
    assert(#current == #original, "Tabs changed while editing; reopen the editor.")
    local by_id, focused = {}, nil
    for i, info in ipairs(current) do
        local id = info.tab:tab_id()
        assert(id == original[i].id, "Tab order changed while editing; reopen the editor.")
        by_id[id] = {
            tab = info.tab,
            title = original[i].title,
            ssh = original[i].ssh,
            ssh_host = original[i].ssh_host,
        }
        if info.is_active then
            focused = info.tab
        end
    end
    return by_id, focused
end

local function validate_result(by_id, result)
    local seen, deleted_set = {}, {}
    for _, id in ipairs(result.deleted or {}) do
        assert(by_id[id] and not deleted_set[id], "Unknown or duplicate deleted tab ID.")
        deleted_set[id] = true
    end
    assert(#result.rows > 0, "Cannot close all tabs.")
    for _, row in ipairs(result.rows) do
        assert(type(row.title) == "string" and not row.title:find("%c"), "Invalid title.")
        if row.id ~= nil then
            assert(by_id[row.id] and not seen[row.id] and not deleted_set[row.id], "Unknown or duplicate tab ID.")
            seen[row.id] = true
        else
            assert(row.title ~= "", "New tabs need a title.")
        end
    end
    for id in pairs(by_id) do
        assert(seen[id] or deleted_set[id], "Missing tab ID in save payload.")
    end
end

local function sync_row(mux, entry, row)
    if entry then
        local tab = entry.tab
        if row.title ~= entry.title then
            tab:set_title(row.title)
        end
        local host_changed = row.ssh_host ~= nil and (row.ssh_host ~= entry.ssh_host or entry.ssh == nil)
        if host_changed then
            ssh_tabs.connect_existing_pane(tab:active_pane(), row.ssh_host, row.title)
        elseif entry.ssh == "disconnected" and row.ssh == "connected" then
            ssh_tabs.reconnect_pane(tab:active_pane())
        end
        return tab, false
    end

    local tab = row.ssh_host
        and ssh_tabs.spawn_tab(mux, row.ssh_host, row.title)
        or mux:spawn_tab { domain = "DefaultDomain" }
    tab:set_title(row.title)
    return tab, true
end

local function move_tab_to(window, mux, tab, index)
    local at_position = mux:tabs_with_info()[index]
    if not at_position or at_position.tab:tab_id() ~= tab:tab_id() then
        tab:activate()
        window:perform_action(act.MoveTab(index - 1), tab:active_pane())
    end
end

local function close_tabs(window, by_id, deleted, focused)
    for _, id in ipairs(deleted or {}) do
        local tab = by_id[id].tab
        if focused and focused:tab_id() == id then
            focused = nil
        end
        tab:activate()
        window:perform_action(act.CloseCurrentTab { confirm = false }, tab:active_pane())
    end
    return focused
end

local function apply(window, mux, original, result)
    local by_id, focused = index_current_tabs(mux, original)
    if result.select ~= nil then
        assert(by_id[result.select], "Unknown tab.").tab:activate()
        return
    end

    validate_result(by_id, result)

    local first_kept = nil
    for i, row in ipairs(result.rows) do
        local tab, is_new = sync_row(mux, row.id ~= nil and by_id[row.id] or nil, row)
        if is_new then
            focused = tab
        end
        first_kept = first_kept or tab
        move_tab_to(window, mux, tab, i)
    end

    focused = close_tabs(window, by_id, result.deleted, focused)
    local target = focused or first_kept
    if target then
        target:activate()
    end
end

return wezterm.action_callback(function(window, pane)
    local mux = window:mux_window()
    local window_id = mux:window_id()
    if editing[window_id] then
        return
    end
    editing[window_id] = true

    local path
    local ok, err = pcall(function()
        local original, cursor = snapshot_tabs(mux)
        path = make_temp_path()
        write_json(path, { tabs = original, cursor = cursor })

        local editor = pane:split {
            direction = "Bottom",
            top_level = true,
            size = 0.4,
            domain = "DefaultDomain",
            args = { "nvim", "-u", "NONE", "-i", "NONE", "-n", "-c", "lua dofile(vim.env.WEZTERM_OIL_LIKE_SCRIPT)" },
            set_environment_variables = {
                WEZTERM_OIL_LIKE_FILE = path,
                WEZTERM_OIL_LIKE_SCRIPT = wezterm.config_dir .. "/tools/oil_like_nvim.lua",
            },
        }
        local editor_id = editor:pane_id()
        while pcall(wezterm.mux.get_pane, editor_id) do
            wezterm.sleep_ms(30)
        end

        local result = read_json(path .. ".result")
        if result then
            apply(window, mux, original, result)
        end
    end)

    if path then
        os.remove(path)
        os.remove(path .. ".draft")
        os.remove(path .. ".result")
    end
    editing[window_id] = nil
    if not ok then
        wezterm.log_error(err)
        window:toast_notification("Tab editor", tostring(err), nil, 5000)
    end
end)
