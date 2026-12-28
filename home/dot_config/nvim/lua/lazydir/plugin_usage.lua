-- lazy.nvim のプラグイン読み込み履歴を記録・確認するための軽量プロファイラ
local M = {}

local STATE_PATH = vim.fn.stdpath("state") .. "/plugin_usage.json"
local recorded_in_session = {} -- 1 セッション内で同じプラグインを重複カウントしないための集合
local pending_records = {} -- 終了時にまとめて書き出すためのセッション内バッファ

-- 保存済みの使用履歴 JSON を読み込む
local function load_state()
    if vim.fn.filereadable(STATE_PATH) ~= 1 then
        return { sessions = 0, plugins = {} }
    end
    local ok, lines = pcall(vim.fn.readfile, STATE_PATH)
    if not ok or #lines == 0 then
        return { sessions = 0, plugins = {} }
    end
    local dec_ok, data = pcall(vim.json.decode, table.concat(lines, "\n"))
    if not dec_ok or type(data) ~= "table" then
        return { sessions = 0, plugins = {} }
    end
    data.sessions = tonumber(data.sessions) or 0
    data.plugins = type(data.plugins) == "table" and data.plugins or {}
    return data
end

-- 使用履歴を JSON ファイルへ保存する
local function save_state(data)
    vim.fn.mkdir(vim.fn.fnamemodify(STATE_PATH, ":h"), "p")
    pcall(vim.fn.writefile, { vim.json.encode(data) }, STATE_PATH)
end

-- セッション内でロードされたプラグインを記録対象に追加する
local function mark_loaded(name)
    if type(name) ~= "string" or name == "" or recorded_in_session[name] then
        return
    end
    recorded_in_session[name] = true
    pending_records[name] = os.date("%Y-%m-%d %H:%M:%S")
end

-- まだ書き出していないセッション内の記録を JSON へマージする
local function flush(increment_session)
    local data = load_state()
    if increment_session then
        data.sessions = data.sessions + 1
    end
    for name, ts in pairs(pending_records) do
        local entry = data.plugins[name] or { count = 0, last_used = "" }
        entry.count = (tonumber(entry.count) or 0) + 1
        entry.last_used = ts
        data.plugins[name] = entry
    end
    pending_records = {}
    save_state(data)
    return data
end

-- lazy.nvim 上で既にロード済みのプラグインを拾う
local function scan_loaded_plugins()
    local ok, lazy = pcall(require, "lazy")
    if not ok then
        return
    end
    for _, plugin in ipairs(lazy.plugins()) do
        if plugin._ and plugin._.loaded then
            mark_loaded(plugin.name)
        end
    end
end

-- 使用状況一覧をスクラッチウィンドウで表示する
function M.show()
    scan_loaded_plugins()
    local data = flush(false)

    local ok, lazy = pcall(require, "lazy")
    local installed = {}
    if ok then
        for _, plugin in ipairs(lazy.plugins()) do
            installed[plugin.name] = true
        end
    end

    local used, unused = {}, {}
    for name, _ in pairs(installed) do
        local entry = data.plugins[name]
        if entry and (entry.count or 0) > 0 then
            table.insert(used, { name = name, count = entry.count, last_used = entry.last_used or "-" })
        else
            table.insert(unused, name)
        end
    end

    table.sort(used, function(a, b)
        if a.count ~= b.count then
            return a.count > b.count
        end
        return a.name < b.name
    end)
    table.sort(unused)

    local lines = {
        string.format("# Plugin Usage (累計セッション: %d)", data.sessions),
        string.format("# 保存先: %s", STATE_PATH),
        "",
        string.format("## 使用履歴あり (%d)", #used),
    }
    for _, item in ipairs(used) do
        table.insert(lines, string.format("  %4d 回  %-30s  最終: %s", item.count, item.name, item.last_used))
    end
    table.insert(lines, "")
    table.insert(lines, string.format("## 未ロード (%d)", #unused))
    for _, name in ipairs(unused) do
        table.insert(lines, "  - " .. name)
    end

    -- フローティングの読み取り専用バッファに表示（q または <Esc> で閉じる）
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].filetype = "markdown"

    local width = math.min(math.floor(vim.o.columns * 0.8), 90)
    local height = math.min(#lines + 2, math.floor(vim.o.lines * 0.8))
    local win = vim.api.nvim_open_win(buf, true, {
        relative = "editor",
        width = width,
        height = height,
        row = math.floor((vim.o.lines - height) / 2),
        col = math.floor((vim.o.columns - width) / 2),
        style = "minimal",
        border = "rounded",
        title = " Plugin Usage ",
        title_pos = "center",
    })
    vim.keymap.set("n", "q", function()
        if vim.api.nvim_win_is_valid(win) then
            vim.api.nvim_win_close(win, true)
        end
    end, { buffer = buf, silent = true })
    vim.keymap.set("n", "<Esc>", function()
        if vim.api.nvim_win_is_valid(win) then
            vim.api.nvim_win_close(win, true)
        end
    end, { buffer = buf, silent = true })
end

-- 自動記録とユーザーコマンドを初期化する
function M.setup()
    local group = vim.api.nvim_create_augroup("PluginUsageTracker", { clear = true })

    -- lazy.nvim がプラグインをロードするたびに記録する
    vim.api.nvim_create_autocmd("User", {
        group = group,
        pattern = "LazyLoad",
        callback = function(ev)
            if type(ev.data) == "string" then
                mark_loaded(ev.data)
            end
        end,
    })

    -- 起動完了時に初期ロード済みのプラグインも拾う
    vim.api.nvim_create_autocmd("VimEnter", {
        group = group,
        callback = function()
            scan_loaded_plugins()
        end,
    })

    -- Neovim 終了時にセッション数とロード履歴をまとめて保存する
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = group,
        callback = function()
            scan_loaded_plugins()
            flush(true)
        end,
    })

    vim.api.nvim_create_user_command("PluginUsage", function()
        M.show()
    end, { desc = "Show plugin usage statistics" })

    vim.api.nvim_create_user_command("PluginUsageReset", function()
        recorded_in_session = {}
        pending_records = {}
        save_state({ sessions = 0, plugins = {} })
        vim.notify("Plugin usage statistics reset", vim.log.levels.INFO)
    end, { desc = "Reset plugin usage statistics" })
end

return M
