-- Pi セッションを現在ディレクトリ基準で読み取り専用一覧表示し、
-- 開いているチャットへのジャンプまたは ACP 復元を行うモジュール。
local M = {}

local ns = vim.api.nvim_create_namespace("pi_sessions")
local HEADER_LINES = 2

local state = {
  restoring = false,
  bufnr = nil,
  entries = {}, -- 1-indexed array matching session lines
}

local function sessions_root()
  local pi_dir = vim.env.PI_CODING_AGENT_DIR or vim.fs.joinpath(vim.uv.os_homedir(), ".pi", "agent")
  return vim.fs.joinpath(pi_dir, "sessions")
end

local function truncate_title(title)
  title = vim.trim((title or ""):gsub("[\r\n]+", " "))
  if title == "" then
    return "(empty session)"
  end
  if vim.fn.strchars(title) > 80 then
    return vim.fn.strcharpart(title, 0, 77) .. "..."
  end
  return title
end

-- CodeCompanion が初回メッセージ先頭に自動付与する `Sharing `...`:\n\n---\n...\n---` を取り除く
local function strip_shared_prefix(text)
  if type(text) ~= "string" then
    return text
  end
  local s = text
  while true do
    local rest = s:match("^%s*Sharing `[^`]+`:[ \t]*\r?\n+%-%-%-[ \t]*\r?\n.-%-%-%-[ \t]*\r?\n?(.*)$")
    if not rest then
      break
    end
    s = rest
  end
  return s
end

local function extract_text(content)
  if type(content) == "string" then
    return strip_shared_prefix(content)
  elseif type(content) == "table" then
    for _, part in ipairs(content) do
      if type(part) == "table" and part.type == "text" and type(part.text) == "string" then
        return strip_shared_prefix(part.text)
      end
    end
  end
  return nil
end

local function parse_pi_session(path, cwd)
  local st = vim.uv.fs_stat(path)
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
  if require("os_wrapper").path.key(header.cwd) ~= cwd then
    f:close()
    return nil
  end

  local custom_title, first_user_msg
  for line in f:lines() do
    if line:find('"session_info"', 1, true) then
      local dok, obj = pcall(vim.json.decode, line)
      if dok and type(obj) == "table" and obj.type == "session_info" and type(obj.name) == "string" and obj.name ~= "" then
        custom_title = obj.name
      end
    elseif not first_user_msg and line:find('"role":"user"', 1, true) then
      local dok, obj = pcall(vim.json.decode, line)
      if dok and type(obj) == "table" and obj.type == "message" and type(obj.message) == "table" and obj.message.role == "user" then
        local txt = extract_text(obj.message.content)
        if txt and vim.trim(txt) ~= "" then
          first_user_msg = txt
        end
      end
    end
  end
  f:close()

  if custom_title and custom_title:match("^%s*Sharing `[^`]+`:") then
    custom_title = nil
  end

  return {
    id = header.id,
    short_id = header.id:sub(1, 8),
    title = truncate_title(custom_title or first_user_msg),
    mtime = st.mtime and st.mtime.sec or 0,
  }
end

local function list_sessions()
  local cwd = require("os_wrapper").path.key(vim.fn.getcwd())
  local results = {}

  local root = sessions_root()
  if vim.fn.isdirectory(root) == 1 then
    for _, dir in ipairs(vim.fn.globpath(root, "*", false, true)) do
      if vim.fn.isdirectory(dir) == 1 then
        for _, file in ipairs(vim.fn.globpath(dir, "*.jsonl", false, true)) do
          local info = parse_pi_session(file, cwd)
          if info then
            table.insert(results, info)
          end
        end
      end
    end
  end

  table.sort(results, function(a, b)
    return a.mtime > b.mtime
  end)
  return results
end

local function find_open_chat(session_id)
  local cc = package.loaded.codecompanion
  if not cc then
    return nil
  end
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].filetype == "codecompanion" then
      local chat = cc.buf_get_chat(bufnr)
      if chat and chat.acp_connection and chat.acp_connection.session_id == session_id then
        return chat, bufnr
      end
    end
  end
  return nil
end

local function render_buffer(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  local entries = list_sessions()
  local utils = require("codecompanion.utils")
  state.entries = entries

  local lines = {
    string.format("# Sessions (%s)  [<CR>:開く  r:更新  Esc/q:閉じる]", vim.fn.getcwd()),
    "",
  }

  local hl_marks = {}
  for _, entry in ipairs(entries) do
    local rel = string.format("%-8s", utils.make_relative(entry.mtime) .. " ago")
    table.insert(lines, string.format("[%s]  %s  %s", entry.short_id, rel, entry.title))
    table.insert(hl_marks, { row = #lines - 1, id_end = #entry.short_id + 2 })
  end

  if #entries == 0 then
    table.insert(lines, "# (セッションがありません)")
  end

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  vim.api.nvim_buf_set_extmark(bufnr, ns, 0, 0, { end_row = 1, end_col = 0, hl_group = "Comment" })
  for _, m in ipairs(hl_marks) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, m.row, 0, { end_col = m.id_end, hl_group = "Comment" })
  end
end

local function close_manager()
  local win = vim.api.nvim_get_current_win()
  if state.bufnr and vim.api.nvim_buf_is_valid(state.bufnr) and vim.api.nvim_win_get_buf(win) == state.bufnr then
    pcall(vim.api.nvim_win_close, win, false)
  end
end

local function restore_with_draft(chat, entry, updates)
  -- restore_session() 内の chat:clear() が入力欄を消すため、復元中に入力した内容を退避・復元する
  local input = chat.ui and chat.ui.input
  local input_buf = input and input.bufnr
  local draft, cursor
  if input_buf and vim.api.nvim_buf_is_valid(input_buf) then
    local lines = vim.api.nvim_buf_get_lines(input_buf, 0, -1, false)
    if #lines > 1 or (lines[1] and lines[1] ~= "") then
      draft = lines
      if input.winnr and vim.api.nvim_win_is_valid(input.winnr) then
        cursor = vim.api.nvim_win_get_cursor(input.winnr)
      end
    end
  end

  if chat.bufnr and vim.api.nvim_buf_is_valid(chat.bufnr) then
    vim.bo[chat.bufnr].modifiable = true
  end
  require("codecompanion.interactions.chat.acp.commands").link_buffer_to_session(chat.bufnr, entry.id)
  require("codecompanion.interactions.chat.acp.render").restore_session(chat, updates)
  chat:set_title(entry.title)
  chat:update_metadata()

  if draft and input_buf and vim.api.nvim_buf_is_valid(input_buf) then
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, draft)
    if cursor and input.winnr and vim.api.nvim_win_is_valid(input.winnr) then
      pcall(vim.api.nvim_win_set_cursor, input.winnr, cursor)
    end
  end
  require("codecompanion.utils").fire("ACPChatRestored", { bufnr = chat.bufnr, session_id = entry.id })
end

local function open_entry(entry)
  if not entry or state.restoring then
    return
  end
  close_manager()

  local live_chat, live_bufnr = find_open_chat(entry.id)
  if live_chat then
    if live_chat.ui and live_chat.ui.open then
      live_chat.ui:open()
    else
      vim.api.nvim_set_current_buf(live_bufnr)
    end
    return
  end

  local cc = require("codecompanion")
  local chat = cc.chat({ params = { adapter = "pi" } })
  if not chat then
    return vim.notify("CodeCompanion チャットを開けませんでした", vim.log.levels.ERROR)
  end

  chat:set_title("読み込み中… " .. entry.title)
  if chat.bufnr and vim.api.nvim_buf_is_valid(chat.bufnr) then
    vim.bo[chat.bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(chat.bufnr, 0, -1, false, { "", "セッションを読み込み中です…" })
    vim.bo[chat.bufnr].modifiable = false
  end
  if chat.ui and chat.ui.input and chat.ui.input:is_visible() then
    chat.ui.input:focus()
  end

  local orig_submit = chat.submit
  chat.submit = function()
    vim.notify("セッションを読み込み中です。完了後に送信してください。", vim.log.levels.WARN)
    return false
  end

  state.restoring = true
  vim.notify("セッションを復元中: " .. entry.title, vim.log.levels.INFO)
  local updates, pre_watcher, post_watcher = {}, nil, nil
  local finished = false

  local function finish(err)
    if finished then
      return
    end
    finished = true
    state.restoring = false
    chat.submit = orig_submit
    if chat.acp_connection then
      chat.acp_connection._loading_session = nil
      chat.acp_connection._on_session_update = nil
    end
    pcall(vim.api.nvim_del_autocmd, pre_watcher)
    pcall(vim.api.nvim_del_autocmd, post_watcher)
    if err then
      chat:set_title(entry.title)
      if chat.bufnr and vim.api.nvim_buf_is_valid(chat.bufnr) then
        vim.bo[chat.bufnr].modifiable = true
        vim.api.nvim_buf_set_lines(chat.bufnr, 0, -1, false, { "" })
      end
      return vim.notify(err .. ": " .. entry.title, vim.log.levels.ERROR)
    end
    vim.notify("セッションを復元しました: " .. entry.title, vim.log.levels.INFO)
  end

  -- ACPSessionPre は handler:ensure_session() 通過後・_establish_session() 直前に発火する。
  -- ここで session_id と _loading_session を設定すると session/new をスキップして直接 session/load が走る。
  pre_watcher = vim.api.nvim_create_autocmd("User", {
    pattern = "CodeCompanionACPSessionPre",
    callback = function()
      local conn = chat.acp_connection
      if not conn or conn.session_id then
        return
      end
      conn.session_id = entry.id
      conn.subagents:forget()
      conn._loading_session = true
      conn._on_session_update = function(update, opts)
        table.insert(updates, { update = update, session_id = opts and opts.session_id })
      end
      return true
    end,
  })

  post_watcher = vim.api.nvim_create_autocmd("User", {
    pattern = "CodeCompanionACPSessionPost",
    callback = function(ev)
      local conn = chat.acp_connection
      if not conn or not ev.data or conn.session_id ~= ev.data.session_id then
        return
      end
      conn._loading_session = nil
      conn._on_session_update = nil
      vim.schedule(function()
        if finished then
          return
        end
        if cc.buf_get_chat(chat.bufnr) ~= chat then
          return finish("復元用のチャットが閉じられました")
        end
        if conn.session_id ~= entry.id then
          return finish("セッションの復元に失敗しました")
        end
        local ok, err = pcall(restore_with_draft, chat, entry, updates)
        if not ok then
          return finish("セッションの復元に失敗しました (" .. tostring(err) .. ")")
        end
        finish()
      end)
      return true
    end,
  })

  vim.defer_fn(function()
    finish("ACP セッションの復元がタイムアウトしました")
  end, (chat.adapter.defaults.timeout or 20000) * 2)
end

function M.open()
  if state.bufnr and vim.api.nvim_buf_is_valid(state.bufnr) then
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(win) == state.bufnr then
        vim.api.nvim_set_current_win(win)
        render_buffer(state.bufnr)
        return
      end
    end
  end

  local bufnr = state.bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    bufnr = vim.api.nvim_create_buf(false, true)
    state.bufnr = bufnr
    vim.bo[bufnr].buftype = "nofile"
    vim.bo[bufnr].bufhidden = "wipe"
    vim.bo[bufnr].swapfile = false
    vim.bo[bufnr].modifiable = false
    vim.bo[bufnr].filetype = "pi_sessions"

    vim.keymap.set("n", "<CR>", function()
      local row = vim.api.nvim_win_get_cursor(0)[1]
      local entry = state.entries[row - HEADER_LINES]
      if entry then
        open_entry(entry)
      end
    end, { buffer = bufnr, silent = true, desc = "Open / Restore Session" })

    local close_opts = { buffer = bufnr, silent = true, nowait = true, desc = "Close Sessions" }
    vim.keymap.set("n", "q", close_manager, close_opts)
    vim.keymap.set("n", "<Esc>", close_manager, close_opts)

    vim.keymap.set("n", "r", function()
      render_buffer(bufnr)
    end, { buffer = bufnr, silent = true, desc = "Refresh Sessions" })
  end

  local win = vim.api.nvim_open_win(bufnr, true, { win = -1, split = "below", height = 16 })
  render_buffer(bufnr)
  if #state.entries > 0 then
    pcall(vim.api.nvim_win_set_cursor, win, { HEADER_LINES + 1, 0 })
  end
end

return M
