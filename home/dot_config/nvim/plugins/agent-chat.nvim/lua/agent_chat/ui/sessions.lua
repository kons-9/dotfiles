local M = {}
local api = vim.api
local transport = require("agent_chat.integrations.broker_client")
local keymaps = require("agent_chat.ui.keymap_hooks")
local layout = require("agent_chat.ui.layout")
local tools = require("agent_chat.ui.tools")
local session_picker = require("agent_chat.ui.session_picker")
local context = require("agent_chat.integrations.buffer_context")
local remembered = {}
local last_backend = {}

local function report(message)
  vim.notify(tostring(message), vim.log.levels.WARN, { title = "AgentChat" })
end

local function dir_key(dir)
  local normalized = vim.fs.normalize(vim.uv.fs_realpath(dir) or dir, { expand_env = false })
  return vim.fn.has("win32") == 1 and normalized:lower() or normalized
end

local function valid_backend(backend)
  if backend == "pi" or backend == "opencode" then return true end
  report("バックエンドは pi または opencode を指定してください")
end

local function load_session(backend, after, request)
  local complete, pending = require("agent_chat").open(nil, backend)
  if not complete then return end
  request(function(err, snapshot)
    if not complete(err, snapshot) then return end
    remembered[snapshot.backend .. "\n" .. dir_key(snapshot.cwd)] = snapshot.id
    last_backend[dir_key(snapshot.cwd)] = snapshot.backend
    if after then after() end
  end, pending)
end

local function open_session(backend, dir, id)
  load_session(backend, nil, function(done)
    transport.request("open", { session = id, backend = backend, cwd = dir }, done)
  end)
end

local function open_workspace(dir, backend, new, after)
  local workspace = dir_key(dir)
  backend = backend and backend ~= "" and backend or last_backend[workspace] or "pi"
  if not valid_backend(backend) then return end
  load_session(backend, after, function(done, pending)
    if new then return transport.request("open", { backend = backend, cwd = dir }, done) end
    transport.request("list", {}, function(err, sessions)
      if not pending() then return end
      if err then return done(err) end
      local fallback
      local target_id = remembered[backend .. "\n" .. workspace]
      for _, item in ipairs(sessions) do
        if item.backend == backend and dir_key(item.cwd) == workspace then
          fallback = item.id
          if item.id == target_id then break end
        end
      end
      transport.request("open", { session = fallback, backend = backend, cwd = dir }, done)
    end)
  end)
end

function M.open(backend, new)
  return open_workspace(vim.fs.normalize(vim.fn.getcwd(), { expand_env = false }), backend, new)
end

function M.toggle()
  if not require("agent_chat").hide_live() then M.open() end
end

local function live_session_label(item)
  return item.backend .. tools.context_badge(item.usage) .. " · " .. item.cwd
    .. (item.busy and " · 応答中" or "") .. " · " .. item.id:sub(1, 8)
end

function M.sessions()
  transport.request("list", { includeUsage = true }, function(err, sessions)
    if err then return report(err) end
    if #sessions == 0 then return report("接続中のセッションはありません。:AgentChat pi で開始できます") end
    vim.ui.select(sessions, {
      prompt = "AgentChat セッション",
      format_item = live_session_label,
    }, function(item)
      if item then open_session(item.backend, item.cwd, item.id) end
    end)
  end)
end

local function saved_pi_session_label(item)
  local title = type(item.title) == "string" and vim.trim(item.title:gsub("%c", " ")) or ""
  if title == "" then title = "無題" end
  if vim.fn.strchars(title) > 48 then title = vim.fn.strcharpart(title, 0, 47) .. "…" end
  local updated_at = type(item.updatedAt) == "string" and item.updatedAt ~= "" and item.updatedAt or "更新日時不明"
  return title .. " · " .. updated_at .. " · " .. item.sessionId:sub(1, 8)
end

local function copy_saved(session_id, dir)
  load_session("pi", function()
    vim.notify("Pi セッションのコピーを開きました（元のセッションは変更されません）",
      vim.log.levels.INFO, { title = "AgentChat" })
  end, function(done)
    transport.request("pi_import", { cwd = dir, source = session_id }, done)
  end)
end

function M.import_pi(source, dir)
  dir = dir or vim.fs.normalize(vim.fn.getcwd(), { expand_env = false })
  if source and source ~= "" then return copy_saved(source, dir) end
  transport.request("pi_sessions", { cwd = dir }, function(err, sessions)
    if err then return report("保存済み Pi セッションの取得に失敗しました: " .. err) end
    if #sessions == 0 then return report("このワークスペースに保存済み Pi セッションはありません") end
    vim.ui.select(sessions, {
      prompt = "保存済み Pi セッションをコピーして開く（元のセッションは変更されません）",
      format_item = saved_pi_session_label,
    }, function(item)
      if item then copy_saved(item.sessionId, dir) end
    end)
  end)
end

local function parse_iso_ms(value)
  if type(value) ~= "string" then return nil end
  local year, month, day, hour, min, sec, frac, tz =
    value:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)%.?(%d*)(.*)$")
  if not year then return nil end
  local tz_seconds = 0
  if tz == "" or tz == "Z" or tz == "z" then
    tz_seconds = 0
  else
    local sign, tz_h, tz_m = tz:match("^([+-])(%d%d):?(%d%d)$")
    if not sign then return nil end
    tz_seconds = (tonumber(tz_h) * 3600 + tonumber(tz_m) * 60) * (sign == "-" and -1 or 1)
  end
  local y, m, d = tonumber(year), tonumber(month), tonumber(day)
  -- Howard Hinnant's civil-from-days formula: exact UTC epoch seconds without local TZ/DST dependence.
  if m <= 2 then y = y - 1 end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  local days = era * 146097 + doe - 719468
  local utc_sec = days * 86400 + tonumber(hour) * 3600 + tonumber(min) * 60 + tonumber(sec) - tz_seconds
  local ms = tonumber((frac .. "000"):sub(1, 3)) or 0
  return utc_sec * 1000 + ms
end

local function item_sort_time(item)
  if type(item.lastPromptAt) == "number" then return item.lastPromptAt end
  if type(item.lastTurn) == "table" and type(item.lastTurn.finishedAt) == "number" then
    return item.lastTurn.finishedAt
  end
  return parse_iso_ms(item.updatedAt) or 0
end

local function sort_by_recent(list)
  local indexed = {}
  for i, item in ipairs(list) do
    indexed[i] = { item = item, time = item_sort_time(item), order = i }
  end
  table.sort(indexed, function(a, b)
    if a.time ~= b.time then return a.time > b.time end
    return a.order < b.order
  end)
  local sorted = {}
  for i, entry in ipairs(indexed) do sorted[i] = entry.item end
  return sorted
end

local function show_session_picker(active_only)
  if session_picker.focus(active_only) then return end

  local current = require("agent_chat").live_session()
  local dir = current and current.cwd or vim.fs.normalize(vim.fn.getcwd(), { expand_env = false })
  local workspace = dir_key(dir)
  local picker
  local generation, populated = 0, false
  local function refresh()
    generation = generation + 1
    local sequence = generation
    local function pending() return sequence == generation and picker.alive() end

    transport.request("list", { includeUsage = true }, function(live_err, live)
      if not pending() then return end
      if live_err then return picker.update({}, "セッション一覧を取得できませんでした: " .. live_err) end
      local items = sort_by_recent(vim.tbl_filter(function(item) return not item.subagent and dir_key(item.cwd) == workspace end, live))
      if active_only then
        return picker.update(items, #items == 0 and "Active なセッションはありません。:AgentChatNew で開始できます" or nil)
      end
      if not populated then
        picker.update(items, "Pi の履歴をロード中…")
        populated = true
      end
      local open_ids = {}
      for _, item in ipairs(items) do
        if item.piSessionId then open_ids[item.piSessionId] = true end
      end
      transport.request("pi_sessions", { cwd = dir, workspacePicker = true }, function(err, saved)
        if not pending() then return end
        local combined = vim.list_slice(items)
        for _, item in ipairs(saved or {}) do
          if not open_ids[item.sessionId] then combined[#combined + 1] = item end
        end
        picker.update(sort_by_recent(combined), err and ("Pi の履歴を取得できませんでした: " .. err) or nil)
      end)
    end)
  end

  local ending = {}
  local function end_session(item)
    if not item.id then return report("保存済みの履歴は終了・削除できません") end
    if ending[item.id] then return end
    local ui = require("agent_chat")
    local title = ui.session_title(item)
    local terminate = "終了する（応答・送信待ち・下書きは破棄。保存済み履歴は残す）"
    ending[item.id] = true
    vim.ui.select({ "キャンセル", terminate }, { prompt = "「" .. title .. "」を終了しますか？" }, function(choice)
      if choice ~= terminate or not picker.alive() then
        ending[item.id] = nil
        return
      end
      transport.request("close", { session = item.id }, function(err)
        ending[item.id] = nil
        if not err then
          ui.session_closed(item.id)
          vim.notify("終了しました: " .. title, vim.log.levels.INFO, { title = "AgentChat" })
        elseif err == "Unknown method" then
          report("個別終了には中間プロセスの更新が必要です。作業後に :AgentChatShutdown を実行してください")
        else
          report(err)
        end
        if picker.alive() then refresh() end
      end)
    end)
  end

  picker = session_picker.open(function(item)
    if item.sessionId then return copy_saved(item.sessionId, dir) end
    open_session(item.backend, item.cwd, item.id)
  end, { right = active_only, refresh = refresh, end_session = end_session })
  picker.update({}, "セッション一覧をロード中…")
  refresh()
end

function M.restart()
  local ui = require("agent_chat")
  local session_titles = require("agent_chat.integrations.session_titles")
  local active_session = ui.live_session()
  local active_id = active_session and active_session.id or nil
  local active_pi_id = active_session and active_session.piSessionId or nil

  transport.request("list", {}, function(list_err, live)
    if list_err then return report("再起動前のセッション一覧を取得できませんでした: " .. list_err) end
    local restore_list, busy_count, skipped = {}, 0, 0
    for _, item in ipairs(live or {}) do
      if not item.subagent then
        if item.busy then busy_count = busy_count + 1 end
        if item.backend == "pi" and type(item.piSessionId) == "string" and item.piSessionId ~= "" then
          restore_list[#restore_list + 1] = {
            cwd = item.cwd,
            piSessionId = item.piSessionId,
            customTitle = session_titles.get(item),
            wasActive = (active_id ~= nil and item.id == active_id)
              or (active_pi_id ~= nil and item.piSessionId == active_pi_id),
          }
        else
          skipped = skipped + 1
        end
      end
    end

    local prompt = string.format("ブローカーを再起動し、Pi セッション %d 件を復元しますか？", #restore_list)
    if busy_count > 0 then
      prompt = prompt .. string.format("\n（注意: %d 件が応答中です。応答と送信待ちは中断されます）", busy_count)
    end
    if skipped > 0 then
      prompt = prompt .. string.format("\n（Pi 以外の %d 件は自動復元されません）", skipped)
    end
    if vim.fn.confirm(prompt, "&No\n&Yes", 1) ~= 2 then return end

    ui.hide_live()
    transport.request("shutdown", {}, function(shut_err)
      if shut_err and not vim.startswith(shut_err, "Chat broker: ") then
        return report("ブローカーの停止に失敗しました: " .. shut_err)
      end
      remembered = {}

      if #restore_list == 0 then
        vim.notify("ブローカーを再起動しました（復元対象のセッションはありません）",
          vim.log.levels.INFO, { title = "AgentChat" })
        return
      end

      vim.notify(string.format("ブローカーを再起動中… %d 件のセッションを復元します", #restore_list),
        vim.log.levels.INFO, { title = "AgentChat" })

      local descriptor = vim.fs.joinpath(vim.fn.stdpath("state"), "chat_bridge", "endpoint.json")
      local deadline = vim.uv.hrtime() + 2000 * 1e6
      local function begin_restore()
        local index, restored, failed, active_restored = 0, 0, 0, nil
        local function next_session()
          index = index + 1
          local entry = restore_list[index]
          if not entry then
            if active_restored then
              open_session(active_restored.backend, active_restored.cwd, active_restored.id)
            end
            local msg = string.format("ブローカーを再起動しました（復元 %d 件%s）",
              restored, failed > 0 and (" / 失敗 " .. failed .. " 件") or "")
            vim.notify(msg, failed > 0 and vim.log.levels.WARN or vim.log.levels.INFO, { title = "AgentChat" })
            return
          end

          transport.request("pi_import", { cwd = entry.cwd, source = entry.piSessionId }, function(err, snapshot)
            if not err and type(snapshot) == "table" then
              restored = restored + 1
              remembered[snapshot.backend .. "\n" .. dir_key(snapshot.cwd)] = snapshot.id
              last_backend[dir_key(snapshot.cwd)] = snapshot.backend
              if entry.customTitle and entry.customTitle ~= "" then
                session_titles.set(snapshot, entry.customTitle)
              end
              if entry.wasActive then active_restored = snapshot end
            else
              failed = failed + 1
            end
            next_session()
          end)
        end
        next_session()
      end

      local function wait_broker_exit()
        if not vim.uv.fs_stat(descriptor) or vim.uv.hrtime() >= deadline then
          return begin_restore()
        end
        vim.defer_fn(wait_broker_exit, 50)
      end
      wait_broker_exit()
    end)
  end, { existing_only = true })
end

function M.workspace_sessions()
  show_session_picker(false)
end

function M.active_sessions()
  show_session_picker(true)
end

local function inspect_diff(ticket)
  local lines = {}
  for _, diff in ipairs(ticket.diffs) do
    local path = diff.path:gsub("%c", " ")
    lines[#lines + 1] = "--- " .. path
    lines[#lines + 1] = "+++ " .. path
    local unified = vim.text.diff(diff.oldText, diff.newText, { ctxlen = 3 })
    for _, line in ipairs(vim.split(unified, "\n", { plain = true, trimempty = true })) do
      lines[#lines + 1] = line
    end
    lines[#lines + 1] = ""
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local origin = api.nvim_get_current_win()
  local win = layout.details(buf, "承認前の差分 / 読み取り専用", "Esc / q 閉じる")
  vim.bo[buf].filetype = "diff"
  vim.bo[buf].modifiable = false
  keymaps.apply("permission_diff", buf, {
    close = function()
      layout.dismiss(win, buf)
      if api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
    end,
  })
end

function M.permission(snapshot)
  if #(snapshot.permissions or {}) == 0 then return report("保留中の承認はありません") end
  local function choose(ticket)
    if not ticket then return end
    local options = vim.deepcopy(ticket.options or {})
    if #(ticket.diffs or {}) > 0 then
      table.insert(options, { name = "差分を見る（承認は保留）", kind = "preview", preview = true })
    end
    table.insert(options, { name = "拒否 / キャンセル", kind = "cancelled" })
    vim.ui.select(options, {
      prompt = "承認: " .. ticket.title,
      format_item = function(option) return "[" .. option.kind .. "] " .. option.name end,
    }, function(option)
      if not option then return end
      if option.preview then return inspect_diff(ticket) end
      transport.request("permission", { session = snapshot.id, id = ticket.id, optionId = option.optionId }, function(err)
        if err then report(err) end
      end)
    end)
  end
  if #snapshot.permissions == 1 then return choose(snapshot.permissions[1]) end
  vim.ui.select(snapshot.permissions, {
    prompt = "承認リクエスト",
    format_item = function(ticket) return ticket.title end,
  }, choose)
end

function M.review()
  local ui = require("agent_chat")
  local snapshot = ui.live_session()
  if not snapshot then return report("先に :AgentChat を開いてください") end
  if not context.can_share_code() then return report("コード共有の設定が無効です") end
  local attachment, err = require("agent_chat.ui.review_comments").attachment(snapshot.cwd)
  if not attachment then return report(err) end
  ui.attach(attachment)
end

function M.review_comments()
  local current = require("agent_chat").live_session()
  return require("agent_chat.ui.review_comments").list(current and current.cwd or vim.fs.normalize(vim.fn.getcwd(), { expand_env = false }))
end

local function attach_context(capture)
  if not context.can_share_code() then return report("コード共有の設定が無効です") end
  -- Capture the live selection or cursor before an asynchronous open.
  local dir = vim.fs.normalize(vim.fn.getcwd(), { expand_env = false })
  local attachment, err = capture(dir)
  if not attachment then return report(err) end
  local ui = require("agent_chat")
  local function add() ui.attach(attachment) end
  local current = ui.live_session()
  if current and dir_key(current.cwd) == dir_key(dir) then return add() end
  open_workspace(dir, nil, false, add)
end

function M.selection()
  return attach_context(function() return context.selection() end)
end

function M.line()
  return attach_context(context.current_line)
end

function M.file()
  return attach_context(function(dir)
    return context.buffer_attachment(api.nvim_get_current_buf(), dir, false)
  end)
end

return M
