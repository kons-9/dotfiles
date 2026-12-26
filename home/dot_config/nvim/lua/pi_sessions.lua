local M = {}

local uv = vim.uv or vim.loop
local api = vim.api

local ns = api.nvim_create_namespace("pi_sessions")
local state_file = vim.fs.joinpath(vim.fn.stdpath("state"), "pi_sessions_opened.json")

-- Runtime state tracked across the Neovim session
local state = {
  setup_done = false,
  running = {},   -- [bufnr] = true
  unread = {},    -- [session_id] = true
  opened = {},    -- [session_id] = true (persisted to state_file)
  restoring = false,
  bufnr = nil,    -- current session manager buffer
  show_all = false,
  entries = {},   -- last rendered entries (indexed by displayed ID)
  order = {},     -- ordered list of displayed IDs
}

--------------------------------------------------------------------------------
-- Persistence for "opened at least once"
--------------------------------------------------------------------------------

local function load_opened_state()
  local f = io.open(state_file, "r")
  if not f then
    return
  end
  local content = f:read("*a")
  f:close()
  local ok, decoded = pcall(vim.json.decode, content)
  if ok and type(decoded) == "table" then
    state.opened = decoded
  end
end

local function save_opened_state()
  vim.fn.mkdir(vim.fn.fnamemodify(state_file, ":h"), "p")
  local f = io.open(state_file, "w")
  if not f then
    return
  end
  local ok, encoded = pcall(vim.json.encode, state.opened)
  if ok then
    f:write(encoded)
  end
  f:close()
end

local function mark_opened(session_id)
  if not session_id or session_id == "" then
    return
  end
  if not state.opened[session_id] then
    state.opened[session_id] = true
    save_opened_state()
  end
end

--------------------------------------------------------------------------------
-- Reading / writing Pi session JSONL files
--------------------------------------------------------------------------------

local function sessions_root()
  return vim.fs.joinpath(vim.fn.expand("~"), ".pi", "agent", "sessions")
end

local function relative_time(mtime_sec)
  local diff = math.max(0, os.time() - (mtime_sec or os.time()))
  if diff < 60 then
    return string.format("%ds ago", diff)
  elseif diff < 3600 then
    return string.format("%dm ago", math.floor(diff / 60))
  elseif diff < 86400 then
    return string.format("%dh ago", math.floor(diff / 3600))
  else
    return string.format("%dd ago", math.floor(diff / 86400))
  end
end

local function extract_text_from_content(content)
  if type(content) == "string" then
    return content
  elseif type(content) == "table" then
    for _, part in ipairs(content) do
      if type(part) == "table" and part.type == "text" and type(part.text) == "string" then
        return part.text
      end
    end
  end
  return nil
end

local function parse_session_file(path)
  local st = uv.fs_stat(path)
  if not st or st.type ~= "file" then
    return nil
  end

  local f = io.open(path, "r")
  if not f then
    return nil
  end

  local first_line = f:read("*l")
  if not first_line then
    f:close()
    return nil
  end

  local ok, header = pcall(vim.json.decode, first_line)
  if not ok or type(header) ~= "table" or header.type ~= "session" or not header.id then
    f:close()
    return nil
  end

  local custom_title = nil
  local first_user_msg = nil
  local last_entry_id = nil

  for line in f:lines() do
    if line:find('"session_info"', 1, true) then
      local dok, obj = pcall(vim.json.decode, line)
      if dok and type(obj) == "table" and obj.type == "session_info" then
        if type(obj.name) == "string" and obj.name ~= "" then
          custom_title = vim.trim(obj.name)
        end
        if type(obj.id) == "string" then
          last_entry_id = obj.id
        end
      end
    elseif not first_user_msg and line:find('"role":"user"', 1, true) then
      local dok, obj = pcall(vim.json.decode, line)
      if dok and type(obj) == "table" and obj.type == "message" and type(obj.message) == "table" then
        if obj.message.role == "user" then
          local txt = extract_text_from_content(obj.message.content)
          if txt then
            txt = vim.trim(txt:gsub("[\r\n]+", " "))
            if txt ~= "" then
              first_user_msg = txt
            end
          end
        end
      end
    end
  end
  f:close()

  local title = custom_title or first_user_msg or "(empty session)"
  if vim.fn.strchars(title) > 80 then
    title = vim.fn.strcharpart(title, 0, 77) .. "..."
  end

  return {
    id = header.id,
    short_id = header.id:sub(1, 8),
    cwd = header.cwd or "",
    path = path,
    title = title,
    mtime = st.mtime and st.mtime.sec or 0,
    last_entry_id = last_entry_id,
    source = "pi",
    adapter = "pi",
  }
end

local function parse_iso8601_utc(s)
  if type(s) ~= "string" then
    return 0
  end
  local y, m, d, H, M, S = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
  if not y then
    return 0
  end
  local local_ts = os.time({
    year = tonumber(y),
    month = tonumber(m),
    day = tonumber(d),
    hour = tonumber(H),
    min = tonumber(M),
    sec = tonumber(S),
  })
  -- UTC 文字列をローカルタイムのオフセットで補正する
  local now = os.time()
  local utc_as_local = os.time(os.date("!*t", now))
  local tz_offset = os.difftime(now, utc_as_local)
  return local_ts + tz_offset
end

local function list_copilot_sessions(show_all)
  local db_path = vim.fs.joinpath(vim.fn.expand("~"), ".copilot", "session-store.db")
  if not uv.fs_stat(db_path) or vim.fn.executable("sqlite3") == 0 then
    return {}
  end

  local out = ""
  local res = vim.system(
    {
      "sqlite3",
      "-readonly",
      "-json",
      db_path,
      "SELECT id, cwd, summary, updated_at FROM sessions ORDER BY updated_at DESC;",
    },
    { text = true }
  ):wait()

  if res.code ~= 0 or not res.stdout or vim.trim(res.stdout) == "" then
    return {}
  end
  out = res.stdout

  local ok, rows = pcall(vim.json.decode, out)
  if not ok or type(rows) ~= "table" then
    return {}
  end

  local cwd = vim.fn.getcwd()
  local results = {}
  for _, row in ipairs(rows) do
    if type(row) == "table" and type(row.id) == "string" and row.id ~= "" then
      local rcwd = type(row.cwd) == "string" and row.cwd or ""
      if show_all or rcwd == cwd then
        local title = (type(row.summary) == "string" and vim.trim(row.summary) ~= "") and vim.trim(row.summary)
          or "(empty session)"
        if vim.fn.strchars(title) > 80 then
          title = vim.fn.strcharpart(title, 0, 77) .. "..."
        end
        table.insert(results, {
          id = row.id,
          short_id = row.id:sub(1, 8),
          cwd = rcwd,
          path = nil,
          title = title,
          mtime = parse_iso8601_utc(row.updated_at),
          last_entry_id = nil,
          source = "copilot",
          adapter = "copilot_acp",
        })
      end
    end
  end

  return results
end

local function list_sessions(show_all)
  local cwd = vim.fn.getcwd()
  local results = {}

  local root = sessions_root()
  if vim.fn.isdirectory(root) == 1 then
    local dirs = vim.fn.globpath(root, "*", false, true)
    for _, dir in ipairs(dirs) do
      if vim.fn.isdirectory(dir) == 1 then
        local files = vim.fn.globpath(dir, "*.jsonl", false, true)
        for _, file in ipairs(files) do
          local info = parse_session_file(file)
          if info and (show_all or info.cwd == cwd) then
            table.insert(results, info)
          end
        end
      end
    end
  end

  for _, info in ipairs(list_copilot_sessions(show_all)) do
    table.insert(results, info)
  end

  table.sort(results, function(a, b)
    return a.mtime > b.mtime
  end)

  return results
end

local function rename_session_file(entry, new_title)
  local f = io.open(entry.path, "a")
  if not f then
    return false
  end
  local id = string.format("%08x", math.random(0, 0x7fffffff))
  local record = {
    type = "session_info",
    id = id,
    parentId = entry.last_entry_id or vim.NIL,
    timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    name = new_title,
  }
  local ok, encoded = pcall(vim.json.encode, record)
  if not ok then
    f:close()
    return false
  end
  f:write(encoded .. "\n")
  f:close()
  entry.title = new_title
  entry.last_entry_id = id
  return true
end

--------------------------------------------------------------------------------
-- Live CodeCompanion chat inspection
--------------------------------------------------------------------------------

local function get_open_chats_by_session()
  local map = {}
  local ok, cc = pcall(require, "codecompanion")
  if not ok then
    return map
  end

  for _, bufnr in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].filetype == "codecompanion" then
      local chat = cc.buf_get_chat(bufnr)
      if chat and chat.acp_connection and chat.acp_connection.session_id then
        local sid = chat.acp_connection.session_id
        map[sid] = {
          bufnr = bufnr,
          chat = chat,
          running = (chat.current_request ~= nil) or (state.running[bufnr] == true),
        }
      end
    end
  end

  return map
end

local function get_session_id_for_buf(bufnr)
  local ok, cc = pcall(require, "codecompanion")
  if not ok then
    return nil, nil
  end
  local chat = cc.buf_get_chat(bufnr)
  if chat and chat.acp_connection and chat.acp_connection.session_id then
    return chat.acp_connection.session_id, chat
  end
  return nil, chat
end

--------------------------------------------------------------------------------
-- Buffer rendering (oil.nvim style)
--------------------------------------------------------------------------------

local function status_for(entry, open_map)
  local live = open_map[entry.id]
  if live and live.running then
    return "●", "DiagnosticWarn"
  elseif state.unread[entry.id] then
    return "✦", "DiagnosticInfo"
  elseif live then
    return "○", "String"
  elseif state.opened[entry.id] then
    return "✓", "Comment"
  else
    return "·", "Comment"
  end
end

local function render_buffer(bufnr)
  if not bufnr or not api.nvim_buf_is_valid(bufnr) then
    return
  end

  local entries = list_sessions(state.show_all)
  local open_map = get_open_chats_by_session()

  state.entries = {}
  state.order = {}

  local scope = state.show_all and "ALL directories" or vim.fn.getcwd()
  local lines = {
    string.format("# Sessions (%s)", scope),
    "# <CR>:開く  :w:変更反映(Piのみリネーム/削除)  a:全Dir切替  r:更新  q:閉じる",
    "# ●:実行中  ✦:完了(未読)  ○:開いている  ✓:開いたことあり  ·:保存済み(閲覧記録なし)",
    "",
  }

  local hl_marks = {}
  local prefix_counts = {}
  for _, entry in ipairs(entries) do
    prefix_counts[entry.short_id] = (prefix_counts[entry.short_id] or 0) + 1
  end

  for _, entry in ipairs(entries) do
    local key = prefix_counts[entry.short_id] == 1 and entry.short_id or entry.id
    state.entries[key] = entry
    table.insert(state.order, key)

    local icon, hl = status_for(entry, open_map)
    local rel = string.format("%-8s", relative_time(entry.mtime))
    local src = string.format("%-7s", entry.source or "pi")
    local dir_suffix = ""
    if state.show_all and entry.cwd ~= "" then
      dir_suffix = string.format(" [%s]", vim.fn.fnamemodify(entry.cwd, ":t"))
    end
    local line = string.format("[%s] %s  %s  %s  %s%s", key, icon, src, rel, entry.title, dir_suffix)
    table.insert(lines, line)
    table.insert(hl_marks, { line_idx = #lines - 1, hl = hl, id_end = #key + 2, icon_bytes = #icon })
  end

  if #entries == 0 then
    table.insert(lines, "# (セッションがありません)")
  end

  vim.bo[bufnr].modifiable = true
  api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modified = false

  api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for i = 0, 2 do
    api.nvim_buf_add_highlight(bufnr, ns, "Comment", i, 0, -1)
  end
  for _, m in ipairs(hl_marks) do
    api.nvim_buf_add_highlight(bufnr, ns, "Comment", m.line_idx, 0, m.id_end)
    api.nvim_buf_add_highlight(bufnr, ns, m.hl, m.line_idx, m.id_end + 1, m.id_end + 1 + m.icon_bytes)
  end
end

local function refresh_if_unmodified()
  if state.bufnr and api.nvim_buf_is_valid(state.bufnr) and not vim.bo[state.bufnr].modified then
    render_buffer(state.bufnr)
  end
end

--------------------------------------------------------------------------------
-- Applying edits on :w (rename & delete like oil.nvim)
--------------------------------------------------------------------------------

local function parse_line(line)
  local short_id, rest = line:match("^%[([0-9a-f%-]+)%]%s+(.*)$")
  if not short_id then
    return nil
  end
  -- Format: "<icon>  <source>  <time ago>  <title>"
  local title = rest:match("^.-%s+%S+%s+%d+[smhd]%s+ago%s+(.+)$")
  if not title then
    title = rest:match("^.-%s+%d+[smhd]%s+ago%s+(.+)$")
  end
  if not title then
    title = rest
  end
  -- Strip trailing " [dirname]" if in show_all mode
  if state.show_all then
    title = title:gsub("%s+%[[^%]]+%]$", "")
  end
  return short_id, vim.trim(title)
end

local function apply_buffer_changes(bufnr)
  local lines = api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local seen = {}
  local renames = {}

  for _, line in ipairs(lines) do
    if not line:match("^#") and vim.trim(line) ~= "" then
      local short_id, new_title = parse_line(line)
      if short_id and state.entries[short_id] then
        seen[short_id] = true
        local entry = state.entries[short_id]
        if new_title and new_title ~= "" and new_title ~= entry.title then
          table.insert(renames, { entry = entry, new_title = new_title })
        end
      end
    end
  end

  local deletes = {}
  for _, short_id in ipairs(state.order) do
    if not seen[short_id] and state.entries[short_id] then
      table.insert(deletes, state.entries[short_id])
    end
  end

  if #renames == 0 and #deletes == 0 then
    vim.bo[bufnr].modified = false
    vim.notify("変更はありません", vim.log.levels.INFO)
    return
  end

  if #deletes > 0 then
    local msg = string.format("%d 件のセッションを削除しますか？", #deletes)
    local choice = vim.fn.confirm(msg, "&Yes\n&No", 2)
    if choice ~= 1 then
      render_buffer(bufnr)
      vim.notify("削除をキャンセルしました", vim.log.levels.INFO)
      return
    end
  end

  local open_map = get_open_chats_by_session()

  for _, r in ipairs(renames) do
    if r.entry.source == "pi" and rename_session_file(r.entry, r.new_title) then
      local live = open_map[r.entry.id]
      if live and live.chat and live.chat.set_title then
        pcall(function()
          live.chat:set_title(r.new_title)
        end)
      end
    elseif r.entry.source ~= "pi" then
      vim.notify(string.format("%s のセッションリネームは未対応です", r.entry.source), vim.log.levels.WARN)
    end
  end

  for _, d in ipairs(deletes) do
    if d.source == "pi" and d.path then
      os.remove(d.path)
      state.unread[d.id] = nil
      state.opened[d.id] = nil
    else
      vim.notify(string.format("%s のセッション削除は未対応です", d.source or "unknown"), vim.log.levels.WARN)
    end
  end
  if #deletes > 0 then
    save_opened_state()
  end

  render_buffer(bufnr)
  vim.notify(
    string.format("反映完了: リネーム %d 件 / 削除 %d 件", #renames, #deletes),
    vim.log.levels.INFO
  )
end

--------------------------------------------------------------------------------
-- Opening / restoring a session in CodeCompanion
--------------------------------------------------------------------------------

local function load_acp_session(chat, entry)
  local conn = chat.acp_connection
  if not conn:can_load_session() then
    return false
  end

  local updates = {}
  local ok = conn:load_session(entry.id, {
    on_session_update = function(update, opts)
      table.insert(updates, { update = update, session_id = opts and opts.session_id })
    end,
  })
  -- CodeCompanion can fall back to session/new and still report success.
  if not ok or conn.session_id ~= entry.id then
    return false
  end

  require("codecompanion.interactions.chat.acp.commands").link_buffer_to_session(chat.bufnr, entry.id)
  require("codecompanion.interactions.chat.acp.render").restore_session(chat, updates)
  chat:set_title(entry.title)
  chat:update_metadata()
  return true
end

local function open_entry(entry)
  if not entry or state.restoring then
    return
  end

  -- Close session list window if it's currently focused
  local manager_win = api.nvim_get_current_win()
  local manager_buf = state.bufnr

  local open_map = get_open_chats_by_session()
  local live = open_map[entry.id]

  if live and live.chat then
    state.unread[entry.id] = nil
    mark_opened(entry.id)
    if manager_buf and api.nvim_buf_is_valid(manager_buf) and api.nvim_win_get_buf(manager_win) == manager_buf then
      pcall(api.nvim_win_close, manager_win, true)
    end
    if live.chat.ui and live.chat.ui.open then
      live.chat.ui:open()
    else
      api.nvim_set_current_buf(live.bufnr)
    end
    return
  end

  local cc = require("codecompanion")
  local chat = cc.chat({ hidden = true, params = { adapter = entry.adapter or "pi" } })
  if not chat then
    vim.notify("CodeCompanion チャットを開けませんでした", vim.log.levels.ERROR)
    return
  end

  state.restoring = true
  local finished = false
  local loading = false
  local watcher
  local function finish(err)
    if finished then
      return
    end
    finished = true
    state.restoring = false
    pcall(api.nvim_del_autocmd, watcher)
    if err then
      if cc.buf_get_chat(chat.bufnr) == chat then
        chat:close()
      end
      vim.notify(err .. ": " .. entry.title, vim.log.levels.ERROR)
      return
    end

    mark_opened(entry.id)
    state.unread[entry.id] = nil
    if api.nvim_win_is_valid(manager_win) and api.nvim_win_get_buf(manager_win) == manager_buf then
      pcall(api.nvim_win_close, manager_win, false)
    end
    chat.ui:open()
    vim.notify("セッションを復元しました: " .. entry.title, vim.log.levels.INFO)
  end

  -- ACPConnected precedes session/new. Wait for that request to finish so it
  -- cannot overwrite the restored ID or consume updates intended for the load.
  watcher = api.nvim_create_autocmd("User", {
    pattern = "CodeCompanionACPSessionPost",
    callback = function(ev)
      local conn = chat.acp_connection
      if conn and ev.data and conn.session_id == ev.data.session_id then
        vim.schedule(function()
          if finished then
            return
          end
          if cc.buf_get_chat(chat.bufnr) ~= chat then
            return finish("復元用のチャットが閉じられました")
          end
          loading = true
          local ok, restored = pcall(load_acp_session, chat, entry)
          if ok and restored then
            finish()
          else
            finish("セッションの復元に失敗しました" .. (ok and "" or " (" .. tostring(restored) .. ")"))
          end
        end)
        return true
      end
    end,
  })
  vim.defer_fn(function()
    if not loading then
      finish("ACP セッションの準備がタイムアウトしました")
    end
  end, (chat.adapter.defaults.timeout or 20000) * 2)
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

function M.open()
  if not state.setup_done then
    M.setup()
  end

  -- Reuse existing buffer if open
  if state.bufnr and api.nvim_buf_is_valid(state.bufnr) then
    for _, win in ipairs(api.nvim_list_wins()) do
      if api.nvim_win_get_buf(win) == state.bufnr then
        api.nvim_set_current_win(win)
        render_buffer(state.bufnr)
        return
      end
    end
  end

  vim.cmd("botright split")
  vim.cmd("resize 16")

  local bufnr = state.bufnr
  if not bufnr or not api.nvim_buf_is_valid(bufnr) then
    bufnr = api.nvim_create_buf(false, true)
    state.bufnr = bufnr
    api.nvim_buf_set_name(bufnr, "pi-sessions://list")
    vim.bo[bufnr].buftype = "acwrite"
    vim.bo[bufnr].bufhidden = "wipe"
    vim.bo[bufnr].swapfile = false
    vim.bo[bufnr].filetype = "pi_sessions"

    api.nvim_create_autocmd("BufWriteCmd", {
      buffer = bufnr,
      callback = function()
        apply_buffer_changes(bufnr)
      end,
    })

    vim.keymap.set("n", "<CR>", function()
      local line = api.nvim_get_current_line()
      local short_id = parse_line(line)
      if short_id and state.entries[short_id] then
        open_entry(state.entries[short_id])
      end
    end, { buffer = bufnr, silent = true, desc = "Open / Restore Pi Session" })

    vim.keymap.set("n", "q", function()
      vim.cmd("close")
    end, { buffer = bufnr, silent = true, desc = "Close Pi Sessions" })

    vim.keymap.set("n", "r", function()
      render_buffer(bufnr)
    end, { buffer = bufnr, silent = true, desc = "Refresh Pi Sessions" })

    vim.keymap.set("n", "a", function()
      state.show_all = not state.show_all
      render_buffer(bufnr)
    end, { buffer = bufnr, silent = true, desc = "Toggle All Directories" })
  end

  api.nvim_win_set_buf(0, bufnr)
  render_buffer(bufnr)

  -- Place cursor on first session line if present
  if #state.order > 0 then
    pcall(api.nvim_win_set_cursor, 0, { 5, 0 })
  end
end

function M.setup()
  if state.setup_done then
    return
  end
  state.setup_done = true
  load_opened_state()

  local aug = api.nvim_create_augroup("PiSessionsTracker", { clear = true })

  api.nvim_create_autocmd("User", {
    group = aug,
    pattern = "CodeCompanionChatSubmitted",
    callback = function(ev)
      local bufnr = ev.data and ev.data.bufnr
      if bufnr then
        state.running[bufnr] = true
        local sid = get_session_id_for_buf(bufnr)
        if sid then
          mark_opened(sid)
          state.unread[sid] = nil
        end
        refresh_if_unmodified()
      end
    end,
  })

  api.nvim_create_autocmd("User", {
    group = aug,
    pattern = "CodeCompanionChatDone",
    callback = function(ev)
      local bufnr = ev.data and ev.data.bufnr
      if bufnr then
        state.running[bufnr] = nil
        local sid, chat = get_session_id_for_buf(bufnr)
        if sid then
          mark_opened(sid)
          if api.nvim_get_current_buf() ~= bufnr then
            state.unread[sid] = true
            local title = (chat and chat.title) or sid:sub(1, 8)
            vim.notify("CodeCompanion 完了: " .. title, vim.log.levels.INFO)
          end
        end
        refresh_if_unmodified()
      end
    end,
  })

  api.nvim_create_autocmd("User", {
    group = aug,
    pattern = { "CodeCompanionChatStopped", "CodeCompanionChatClosed" },
    callback = function(ev)
      local bufnr = ev.data and ev.data.bufnr
      if bufnr then
        state.running[bufnr] = nil
        refresh_if_unmodified()
      end
    end,
  })

  api.nvim_create_autocmd("User", {
    group = aug,
    pattern = { "CodeCompanionACPConnected", "CodeCompanionACPChatRestored" },
    callback = function(ev)
      local bufnr = ev.data and ev.data.bufnr
      if bufnr then
        local sid = get_session_id_for_buf(bufnr)
        if sid then
          mark_opened(sid)
          state.unread[sid] = nil
        end
        refresh_if_unmodified()
      end
    end,
  })

  api.nvim_create_autocmd("BufEnter", {
    group = aug,
    callback = function(ev)
      if vim.bo[ev.buf].filetype == "codecompanion" then
        local sid = get_session_id_for_buf(ev.buf)
        if sid then
          mark_opened(sid)
          if state.unread[sid] then
            state.unread[sid] = nil
            refresh_if_unmodified()
          end
        end
      end
    end,
  })
end

return M
