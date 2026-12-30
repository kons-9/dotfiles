-- Runs in the temporary bottom Neovim split, without loading the user's init.lua.
local path = assert(vim.env.WEZTERM_OIL_LIKE_FILE)
local snapshot = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
local buffer = vim.api.nvim_get_current_buf()

local HOST_PATTERN = "^[%w%.%-%_@:]+$"

local function fail(msg)
    error(msg, 0)
end

local function validate_host(host)
    if not host:match(HOST_PATTERN) then
        fail("Invalid SSH host: " .. host)
    end
    return host
end

local function format_line(tab)
    local prefix = ""
    if tab.ssh == "connected" then
        prefix = tab.ssh_host and ("ssh " .. tab.ssh_host .. ": ") or "ssh: "
    elseif tab.ssh == "disconnected" then
        prefix = tab.ssh_host and ("ssh! " .. tab.ssh_host .. ": ") or "ssh!: "
    end
    return string.format("@%d  %s%s", tab.id, prefix, tab.title)
end

local function parse_ssh_spec(text, allow_disconnected)
    local trimmed = vim.trim(text)
    if allow_disconnected then
        local host, name = trimmed:match("^ssh!%s+(%S+):%s*(.*)$")
        if host then
            return { ssh = "disconnected", ssh_host = validate_host(host), title = name ~= "" and name or host }
        end
        local bare = trimmed:match("^ssh!:%s*(.*)$")
        if bare then
            return { ssh = "disconnected", title = bare }
        end
    end

    local host, name = trimmed:match("^ssh%s+(%S+):%s*(.*)$")
    if host then
        return { ssh = "connected", ssh_host = validate_host(host), title = name ~= "" and name or host }
    end
    if allow_disconnected then
        local bare = trimmed:match("^ssh:%s*(.*)$")
        if bare then
            return { ssh = "connected", title = bare }
        end
    end
    return { title = allow_disconnected and text or trimmed }
end

local function parse_line(line)
    local id, rest = line:match("^@(%d+)%s+(.*)$")
    if id then
        local row = parse_ssh_spec(rest, true)
        row.id = tonumber(id)
        return row
    end
    if line:match("^@%d") then
        fail("Keep a space between the tab ID and its title.")
    end
    local row = parse_ssh_spec(line, false)
    row.ssh = nil
    return row
end

local function collect_plan(lines, orig_by_id)
    local rows, seen, warnings = {}, {}, {}
    for _, line in ipairs(lines) do
        if line:find("%S") then
            local row = parse_line(line)
            if row.id ~= nil then
                if not orig_by_id[row.id] or seen[row.id] then
                    fail("Unknown or duplicate tab ID: @" .. row.id)
                end
                seen[row.id] = true
                local orig = orig_by_id[row.id]
                if row.ssh_host and row.ssh_host ~= orig.ssh_host then
                    if orig.ssh == "connected" then
                        warnings[#warnings + 1] = string.format(
                            "@%d (%s) is already connected via SSH; changing to 'ssh %s' may run inside the remote shell.",
                            row.id, orig.title, row.ssh_host
                        )
                    else
                        warnings[#warnings + 1] = string.format(
                            "@%d (%s) will run 'ssh %s' in the existing pane.",
                            row.id, orig.title, row.ssh_host
                        )
                    end
                end
            end
            if row.title:find("%c") then
                fail("Tab titles cannot contain control characters.")
            end
            rows[#rows + 1] = row
        end
    end

    if #rows == 0 then
        fail("Cannot close all tabs.")
    end

    local deleted = {}
    for _, tab in ipairs(snapshot.tabs) do
        if not seen[tab.id] then
            deleted[#deleted + 1] = tab.id
            warnings[#warnings + 1] = string.format("Close tab @%d (%s)", tab.id, tab.title)
        end
    end
    return rows, deleted, warnings
end

local function submit(result)
    local draft = path .. ".draft"
    if vim.fn.writefile({ vim.json.encode(result) }, draft, "b") ~= 0 then
        fail("Could not save tab edits.")
    end
    assert(vim.uv.fs_rename(draft, path .. ".result"))
    vim.bo[buffer].modified = false
    vim.schedule(function()
        vim.cmd("qa!")
    end)
end

local initial_lines, orig_by_id = {}, {}
for i, tab in ipairs(snapshot.tabs) do
    initial_lines[i] = format_line(tab)
    orig_by_id[tab.id] = tab
end

vim.api.nvim_buf_set_name(buffer, "WezTerm Tabs")
vim.bo.buftype = "acwrite"
vim.bo.swapfile = false
vim.wo.number = true
vim.wo.cursorline = true
vim.wo.winbar = "Tab editor | o: add (or 'ssh host: name') | dd: close/move | Enter: switch | :w: apply | q: quit"
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, initial_lines)
vim.bo.modified = false
vim.api.nvim_win_set_cursor(0, { snapshot.cursor, 0 })

vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buffer,
    callback = function()
        local ok, err = pcall(function()
            local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
            local rows, deleted, warnings = collect_plan(lines, orig_by_id)
            if #warnings > 0 then
                local msg = "Confirm changes:\n- " .. table.concat(warnings, "\n- ") .. "\n\nContinue?"
                if vim.fn.confirm(msg, "&Yes\n&No", 2, "Warning") ~= 1 then
                    vim.notify("Cancelled.", vim.log.levels.INFO)
                    return
                end
            end
            submit { rows = rows, deleted = deleted }
        end)
        if not ok then
            vim.notify(tostring(err), vim.log.levels.ERROR)
        end
    end,
})

vim.keymap.set("n", "<CR>", function()
    if vim.bo[buffer].modified then
        vim.notify("Save with :w or discard with :q! first.", vim.log.levels.WARN)
        return
    end
    local ok, row = pcall(parse_line, vim.api.nvim_get_current_line())
    if ok and row.id ~= nil and orig_by_id[row.id] then
        submit { select = row.id }
    end
end, { buffer = buffer })

vim.keymap.set("n", "q", function()
    if vim.bo[buffer].modified then
        vim.notify("Unsaved changes: :w to apply or :q! to discard.", vim.log.levels.WARN)
        return
    end
    vim.cmd("qa!")
end, { buffer = buffer })
