local M = {}
local api = vim.api
local ai_review = require("agent_chat.integrations.ai_review")
local chronicle = require("agent_chat.core.chronicle")
local commands = require("agent_chat.core.commands")
local keymaps = require("agent_chat.ui.keymap_hooks")
local layout = require("agent_chat.ui.layout")
local pending_enqueues = require("agent_chat.ui.pending_enqueues")
local project_context = require("agent_chat.integrations.project_context")
local render = require("agent_chat.ui.render")
local session_context = require("agent_chat.ui.session_context")
local session_titles = require("agent_chat.integrations.session_titles")
local tools = require("agent_chat.ui.tools")
local ns = api.nvim_create_namespace("chat_preview")
local active
local drafts = {}
local pending_sends = {}
local seen_turns = {}
local reconnect_cooldown_ns = 2 * 1e9

local palette = {
  Surface = { fg = "#dce4f4", bg = "#161d2b" },
  Composer = { fg = "#e7f3ff", bg = "#202c41" },
  Title = { fg = "#8ce6e1", bg = "#161d2b", bold = true },
  UserTitle = { fg = "#abceff", bg = "#284369", bold = true },
  User = { fg = "#f2f7ff", bg = "#284369" },
  Agent = { fg = "#8ce6e1", bold = true },
  Heading = { fg = "#f2ecb9", bold = true },
  Strong = { bold = true },
  Emphasis = { italic = true },
  Strike = { strikethrough = true },
  InlineCode = { fg = "#b8e3d7", bg = "#243349" },
  Link = { fg = "#91b8f3", underline = true },
  Quote = { fg = "#9aaac6", italic = true },
  TableHeader = { fg = "#8ce6e1", bold = true },
  Text = { fg = "#dce4f4" },
  CodeTitle = { fg = "#a9cdfd", bg = "#243349", bold = true },
  Code = { fg = "#b8e3d7", bg = "#101724" },
  Warning = { fg = "#e8b77c" },
  Activity = { fg = "#91b8f3" },
  Muted = { fg = "#9aaac6" },
  Footer = { fg = "#9aaac6", bg = "#161d2b" },
}

local function scratch(locked)
  local buf = api.nvim_create_buf(false, true)
  -- Keep the composer readable until the scheduled WinClosed handler saves it.
  vim.bo[buf].bufhidden = locked and "wipe" or "hide"
  vim.bo[buf].modifiable = not locked
  return buf
end

local function valid(state)
  return active == state and layout.owns(state.header_win, state.header)
    and layout.owns(state.chat_win, state.chat) and layout.owns(state.input_win, state.input)
end

local function latest_snapshot(state)
  return state.pending_snapshot or state.snapshot
end

local function busy(state)
  local current = latest_snapshot(state)
  return state.waiting or (current and (current.busy or pending_sends[current.id] ~= nil
    or pending_enqueues.has_pending(current.id)))
end

local function queue_request(state, method, params)
  if not valid(state) or state.offline then return end
  require("agent_chat.integrations.broker_client").request(method, params, function(err)
    if err then vim.notify(err, vim.log.levels.ERROR, { title = "AgentChat" }) end
  end)
end

local function remove_queued_prompt(state, id, heading)
  vim.ui.select({ "取り消す", "保持する" }, { prompt = "送信待ちを取り消す: " .. heading }, function(choice)
    if choice ~= "取り消す" or not valid(state) or state.offline then return end
    local current = latest_snapshot(state)
    for _, waiting in ipairs(current.queue or {}) do
      if waiting.id == id then
        return queue_request(state, "queue_remove", { session = current.id, id = id })
      end
    end
  end)
end

local function composer_for(id)
  local state = active
  if state and state.draft_ready and state.snapshot.id == id and layout.is_scratch(state.input) then
    return state
  end
end

local function restore_draft(id, ticket)
  local state = composer_for(id)
  local draft = state and { lines = api.nvim_buf_get_lines(state.input, 0, -1, false), attachments = state.attachments }
    or drafts[id] or { lines = { "" }, attachments = {} }
  local lines = vim.list_extend({}, ticket.lines)
  if #draft.lines > 1 or draft.lines[1] ~= "" then
    lines[#lines + 1] = ""
    vim.list_extend(lines, draft.lines)
  end
  local attachments = vim.list_extend(vim.list_extend({}, ticket.attachments), draft.attachments)
  if state then
    api.nvim_buf_set_lines(state.input, 0, -1, false, lines)
    state.attachments = attachments
  else
    drafts[id] = { lines = lines, attachments = attachments }
  end
end

local function same_value(a, b)
  return a == b or vim.deep_equal(a, b)
end

local function cached_turn(previous, message, width, expanded)
  if previous and previous.width == width and previous.text == message.text and previous.time == message.time
      and previous.agent == message.agent and previous.role == message.role and previous.streaming == message.streaming
      and previous.expanded == expanded and same_value(previous.tools, message.tools)
      and same_value(previous.toolOffsets, message.toolOffsets)
      and same_value(previous.attachmentOffsets, message.attachmentOffsets) then
    return previous
  end
  return {
    width = width, text = message.text, time = message.time, agent = message.agent, role = message.role,
    streaming = message.streaming, expanded = expanded, tools = message.tools, toolOffsets = message.toolOffsets,
    attachmentOffsets = message.attachmentOffsets,
    rows = render.turn(message, width, tools.fold_rows(message.tools, expanded), expanded),
  }
end

local function update_composer_bar(state)
  local title, hint = " あなた → " .. state.agent, "Enter 送信 (Normal)"
  if state.loading then hint = "ロード中 · 下書き" end
  if state.load_error then hint = "未接続 · 下書き" end
  if state.snapshot or state.loading or state.load_error then
    local count = #state.attachments
    title = title .. " · " .. (count == 0 and "添付なし" or ("添付%d件"):format(count))
  end
  local bar = layout.bar(title .. " ", "ChatPreviewTitle") .. "%=%<" .. layout.bar(hint .. " ", "ChatPreviewMuted")
  if bar ~= state.composer_bar then
    layout.set_options(state.input_win, { winbar = bar })
    state.composer_bar = bar
  end
end

local function footer_fields(source, width)
  local fields = vim.list_slice(source)
  local cells_of = vim.fn.strdisplaywidth
  -- Leave room for the total before abbreviating the model. If necessary,
  -- keep the currency amount and leave its yen estimate in the header.
  if width - cells_of(fields[2]) - 3 < 8 then fields[2] = fields[2]:gsub("%([^()]*%)$", "") end
  local model_width = width - cells_of(fields[2]) - 3
  if model_width > 0 and cells_of(fields[1]) > model_width then
    local short = fields[1]:match("[^/]+$") or fields[1]
    fields[1] = cells_of(short) <= model_width and short
      or api.nvim_eval_statusline(layout.bar(short, "ChatPreviewFooter") .. "%<", { maxwidth = model_width }).str
  end
  return fields
end

local function response_receipt(fields, width, turn_cost)
  local budget = math.max(1, width - 2)
  local source = vim.list_slice(fields)
  if type(turn_cost) == "table" then
    source[2] = tools.turn_cost_label(turn_cost)
  end
  local compact = footer_fields(source, budget + 1)
  local text = compact[1] .. " · " .. compact[2]
  if vim.fn.strdisplaywidth(text) > budget then text = compact[2] end
  if vim.fn.strdisplaywidth(text) > budget then
    text = api.nvim_eval_statusline(layout.bar(text, "ChatPreviewMuted") .. "%<", { maxwidth = budget }).str
  end
  local indent = math.max(0, budget - vim.fn.strdisplaywidth(text))
  return { text = string.rep(" ", indent) .. text, hl = "ChatPreviewMuted", col = indent }
end

local function draw(state, follow)
  update_composer_bar(state)
  local cursor = api.nvim_win_get_cursor(state.chat_win)
  local width = api.nvim_win_get_width(state.chat_win)
  local anchor, offset
  if not follow and state.width and width ~= state.width then
    for index, span in ipairs(state.spans) do
      if cursor[1] >= span.first and cursor[1] <= span.last then
        anchor, offset = index, cursor[1] - span.first
        break
      end
    end
  end
  state.width = width
  state.turn_at, state.row_actions, state.spans = {}, {}, {}
  local rows, marks, cache = { "" }, {}, {}
  local latest_reply
  if state.snapshot then
    for index = #state.messages, 1, -1 do
      local message = state.messages[index]
      if message.role == "assistant" and message.text ~= "" then
        latest_reply = index
        break
      end
    end
  end
  for index, message in ipairs(state.messages) do
    local first = #rows + 1
    local block = cached_turn(state.render_cache and state.render_cache[index], message, width, state.expanded[index])
    cache[index] = block
    for _, row in ipairs(block.rows) do
      rows[#rows + 1] = row.text
      marks[#rows] = row
      if row.fold then state.turn_at[#rows] = { turn = index, key = row.fold } end
    end
    if index == latest_reply then
      local receipt = response_receipt(state.header_fields, width, message.turnCost)
      rows[#rows + 1], marks[#rows + 1] = receipt.text, receipt
    end
    rows[#rows + 1] = ""
    state.spans[index] = { first = first, last = #rows }
  end
  local function status(text, hl, action)
    rows[#rows + 1] = "   " .. text:gsub("%c", " ")
    marks[#rows] = { text = rows[#rows], col = 0, hl = hl }
    if action then state.row_actions[#rows] = action end
  end
  local snapshot = state.snapshot
  for _, path in ipairs(state.project_paths or {}) do
    local display = vim.fs.relpath(snapshot.cwd, path)
      or ("%s (%s)"):format(vim.fs.basename(path), vim.fn.fnamemodify(vim.fs.dirname(path), ":~"))
    status("指示（自動検出）: " .. display, "ChatPreviewActivity")
  end
  if state.loading then
    status("•  セッションをロード中… 下書きを入力できます", "ChatPreviewActivity")
  elseif state.load_error then
    status("! セッションを開けませんでした: " .. state.load_error, "ChatPreviewWarning")
  elseif state.offline then
    local text = state.reconnecting and "接続を復旧中…" or "接続切断 [Enter で再接続]  " .. state.offline
    status(text, "ChatPreviewWarning", state.reconnect)
  elseif snapshot and #(snapshot.permissions or {}) > 0 then
    status(("! 承認待ち %d 件  [Enter]  %s"):format(#snapshot.permissions, snapshot.permissions[1].title),
      "ChatPreviewWarning", function() require("agent_chat.ui.sessions").permission(state.snapshot) end)
  elseif busy(state) then
    status("•  " .. state.agent .. " が返答を作成中…  [q で停止]", "ChatPreviewAgent")
  end
  if snapshot and snapshot.error then status("! " .. snapshot.error, "ChatPreviewWarning") end
  if snapshot then
    local online = not state.offline
    for _, item in ipairs(snapshot.queue or {}) do
      local heading = item.heading ~= "" and item.heading or "（見出しなし）"
      status("送信待ち  " .. (online and "[Enter で取消]  " or "") .. heading, "ChatPreviewActivity",
        online and function() remove_queued_prompt(state, item.id, heading) end)
    end
    if snapshot.queuePaused then
      local can_resume = online and not snapshot.busy
      status("送信待ちを一時停止中" .. (can_resume and "  [Enter で再開]" or ""), "ChatPreviewWarning", can_resume and function()
        local current = latest_snapshot(state)
        if current.queuePaused and not current.busy then
          queue_request(state, "queue_resume", { session = current.id })
        end
      end)
    end
  end
  if state.legacy_timeline then
    status("! 旧形式の実行履歴：順番の記録がありません。作業後に :AgentChatShutdown で中間プロセスを更新できます。",
      "ChatPreviewWarning")
  end
  for index, attachment in ipairs(state.attachments) do
    status("添付: " .. attachment.label .. "  [未送信 / Enter で解除]", "ChatPreviewActivity", function()
      table.remove(state.attachments, index)
      draw(state, false)
    end)
  end
  local prefix = 0
  local previous = state.rows or {}
  while rows[prefix + 1] and rows[prefix + 1] == previous[prefix + 1] do
    local old, new = state.marks[prefix + 1], marks[prefix + 1]
    if old ~= new and (not old or not new or old.hl ~= new.hl or old.col ~= new.col
        or not vim.deep_equal(old.spans, new.spans)) then break end
    prefix = prefix + 1
  end
  if prefix < #rows or prefix < #previous then
    local buf = state.chat
    api.nvim_buf_clear_namespace(buf, ns, prefix, -1)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, prefix, -1, false, vim.list_slice(rows, prefix + 1))
    vim.bo[buf].modifiable = false
    for index = prefix + 1, #rows do
      local data = marks[index]
      if data and #data.text > data.col then
        api.nvim_buf_set_extmark(buf, ns, index - 1, data.col, { end_col = #data.text, hl_group = data.hl })
        for _, span in ipairs(data.spans or {}) do
          if span.hl and span.finish > span.start then
            api.nvim_buf_set_extmark(buf, ns, index - 1, span.start, { end_col = span.finish, hl_group = span.hl, priority = 110 })
          end
        end
      end
    end
  end
  state.rows, state.marks, state.render_cache = rows, marks, cache
  local span = anchor and state.spans[anchor]
  local row = follow and #rows or (span and math.min(span.first + offset, span.last)) or math.min(cursor[1], #rows)
  api.nvim_win_set_cursor(state.chat_win, { row, math.min(cursor[2], #rows[row]) })
end

local function seed()
  local intro = "## はい、次の発言には影響しません。\n- 発言ごとに **Markdown** を描画\n"
  local rest = table.concat({
    "- ツールと SubAgent はそれぞれ折りたたみ表示",
    "",
    "> 途中でマークアップが崩れても、次の発言は独立して表示します。",
    "",
    "| 操作 | キー |",
    "| --- | --- |",
    "| ペイン切替 | `Tab` |",
    "| リンクを開く | `gx` |",
    "",
    "[CommonMark](https://commonmark.org/) の記法を表示できます。",
  }, "\n")
  return {
    { role = "user", time = "14:32", text = "Markdown が途中で途切れたらどうなる？" },
    { role = "assistant", time = "14:32", text = "この返答で、わざと閉じずに送ってみます。\n```lua\nreturn { ready = true }" },
    { role = "user", time = "14:33", text = "その次のメッセージは普通に読める？" },
    {
      role = "assistant", time = "14:33",
      text = intro .. rest,
      toolOffsets = { #intro, #intro, #intro + #rest, #intro + #rest },
      tools = {
        { id = "read-1", kind = "read", target = "AGENTS.md", status = "completed" },
        { id = "read-2", kind = "read", target = "README.md", status = "completed" },
        { id = "edit", kind = "edit", title = "Edit", status = "completed", details = { "README.md の章を更新（表示例）" } },
        { id = "scout", title = "subagent", status = "completed", subagents = { {
          agent = "scout", model = "github-copilot/gpt-6.2-sol", status = "completed",
          task = "発言の境界を確認", output = "後続メッセージへの影響なし",
          cost = { amount = 0.003674, currency = "USD" }, usage = { input = 1662, output = 35, cacheRead = 0, cacheWrite = 0 },
        } } },
      },
    },
  }
end

local function dismiss(win, buf, fallback)
  layout.dismiss(win, buf, fallback)
  if not layout.is_scratch(buf) then return end
  -- A normal :split may also display the same scratch buffer. Remove those
  -- copies without closing panes the user has repurposed for other files.
  for _, copy in ipairs(vim.fn.win_findbuf(buf)) do layout.dismiss(copy, buf, fallback) end
  if layout.is_scratch(buf) then api.nvim_buf_delete(buf, { force = true }) end
end

local function close(state)
  if active ~= state then return end
  active = nil
  if state.unsubscribe then state.unsubscribe() end
  if state.draft_ready then
    local id = state.snapshot.id
    if layout.is_scratch(state.input) then
      drafts[id] = { lines = api.nvim_buf_get_lines(state.input, 0, -1, false), attachments = state.attachments }
    else
      -- An empty composer may have been reused by :enew. Keep its attachments
      -- but never read the replacement file into the draft or delete that file.
      local draft = drafts[id] or { lines = { "" }, attachments = {} }
      vim.list_extend(draft.attachments, state.attachments)
      drafts[id] = draft
    end
  end
  if state.group then pcall(api.nvim_del_augroup_by_id, state.group) end
  local focused = api.nvim_get_current_buf()
  local owned_focus = layout.is_scratch(focused) and (focused == state.input or focused == state.chat or focused == state.header
    or (state.inspector and focused == state.inspector.buf)
    or (state.context_view and focused == state.context_view.buf))
  if state.context_view then dismiss(state.context_view.win, state.context_view.buf, state.origin_buf) end
  if state.inspector then dismiss(state.inspector.win, state.inspector.buf, state.origin_buf) end
  dismiss(state.header_win, state.header, state.origin_buf)
  dismiss(state.input_win, state.input, state.origin_buf)
  dismiss(state.chat_win, state.chat, state.origin_buf)
  if owned_focus and api.nvim_win_is_valid(state.origin_win)
      and api.nvim_win_get_tabpage(state.origin_win) == api.nvim_get_current_tabpage() then
    api.nvim_set_current_win(state.origin_win)
  end
end

function M.session_title(snapshot, custom)
  if custom == nil then custom = session_titles.get(snapshot) end
  for _, value in ipairs({ custom or "", snapshot.title or "", snapshot.firstPrompt or "" }) do
    local heading = vim.trim(value:gsub("%c", " "))
    if heading ~= "" then return heading end
  end
  return "新しいチャット"
end

function M.turn_unseen(snapshot)
  return snapshot.lastTurn and snapshot.lastTurn.index > (seen_turns[snapshot.id] or 0)
end

local function latest_user(messages)
  for index = #messages, 1, -1 do
    if messages[index].role == "user" then return messages[index] end
  end
end

local function update_header(state)
  local snapshot = state.snapshot
  local title = snapshot and M.session_title(snapshot, state.custom_title) or (state.loading and "ロード中…")
    or (state.load_error and "ロード失敗") or "ChatPreview"
  if state.header_snapshot ~= snapshot or not state.header_fields then
    state.header_snapshot = snapshot
    state.header_fields = tools.header_fields(snapshot)
  end
  local fields = state.header_fields
  local width = api.nvim_win_get_width(state.header_win)
  local budget = math.max(1, width - 1)
  local function fits(text) return vim.fn.strdisplaywidth(text) <= budget end
  local top = table.concat(fields, ", ")
  local mode = snapshot and snapshot.planMode and " [PLAN]" or ""
  local rows = { " " .. state.agent .. mode .. " / " .. title }
  local prompt = latest_user(snapshot and snapshot.messages or state.messages)
  local bubble = prompt and render.prompt_preview(prompt, width) or {}
  for _, row in ipairs(bubble) do rows[#rows + 1] = row.text end
  if not fits(top) then
    top = fields[1]
    local function add(text)
      if not fits(text) then
        text = api.nvim_eval_statusline(layout.bar(text, "ChatPreviewTitle") .. "%<", { maxwidth = budget }).str
      end
      rows[#rows + 1] = string.rep(" ", math.max(0, budget - vim.fn.strdisplaywidth(text))) .. text
    end
    -- Keep the title and latest prompt above the wrapped metrics.
    local line = ""
    for index = 2, #fields do
      local candidate = line == "" and fields[index] or line .. ", " .. fields[index]
      if line ~= "" and not fits(candidate) then
        add(line)
        line = fields[index]
      else
        line = candidate
      end
    end
    if line ~= "" then add(line) end
  end
  local model_bar = layout.bar("", "ChatPreviewTitle") .. "%=" .. layout.bar(top .. " ", "ChatPreviewTitle") .. "%<"
  if model_bar ~= state.model_bar then
    layout.set_options(state.header_win, { winbar = model_bar })
    state.model_bar = model_bar
  end
  if not vim.deep_equal(rows, state.header_rows) or not vim.deep_equal(bubble, state.header_bubble) then
    vim.bo[state.header].modifiable = true
    api.nvim_buf_set_lines(state.header, 0, -1, false, rows)
    vim.bo[state.header].modifiable = false
    api.nvim_buf_clear_namespace(state.header, ns, 0, -1)
    for index, row in ipairs(bubble) do
      api.nvim_buf_set_extmark(state.header, ns, index, row.col, { end_col = #row.text, hl_group = row.hl })
    end
    state.header_rows, state.header_bubble = rows, bubble
  end
  local height = #rows + 1 -- includes the model winbar
  if api.nvim_win_get_height(state.header_win) ~= height then api.nvim_win_set_height(state.header_win, height) end
end

function M.rename()
  local state = active
  local snapshot = state and state.snapshot
  if not snapshot or not valid(state) then
    return vim.notify("先に :AgentChat を開いてください", vim.log.levels.WARN, { title = "AgentChat" })
  end
  vim.ui.input({ prompt = "セッションタイトル（空欄で既定に戻す）: ", default = M.session_title(snapshot) }, function(value)
    if value == nil or not valid(state) then return end
    local title = vim.trim(value:gsub("%c", " "))
    if vim.fn.strchars(title) > 120 then
      return vim.notify("セッションタイトルは120文字までです", vim.log.levels.WARN, { title = "AgentChat" })
    end
    local ok, err = session_titles.set(snapshot, title)
    if not ok then return vim.notify(tostring(err), vim.log.levels.ERROR, { title = "AgentChat" }) end
    state.custom_title = title ~= "" and title or false
    update_header(state)
  end)
end

local function update_footer(state)
  local group = "ChatPreviewFooter"
  local hint = " q 停止 · Ctrl+Space 補完 · Esc 閉じる "
  local bar = layout.bar(hint, group) .. "%<"
  if state.snapshot then
    local width = api.nvim_win_get_width(state.input_win)
    local fields = footer_fields(state.header_fields, width)
    local selected, used = {}, 0
    for _, index in ipairs({ 2, 1, 5, 4, 3 }) do
      local cells = vim.fn.strdisplaywidth(fields[index]) + (used == 0 and 0 or 2)
      if used + cells + 1 <= width then
        selected[index], used = true, used + cells
      end
    end
    local visible = {}
    for index, text in ipairs(fields) do
      if selected[index] then visible[#visible + 1] = text end
    end
    if used + vim.fn.strdisplaywidth(hint) + 2 > width then hint = "" end
    local right = #visible > 0 and table.concat(visible, ", ") or fields[2]
    bar = layout.bar(hint, group) .. "%=" .. layout.bar(right .. " ", group) .. "%<"
  end
  if bar ~= state.footer_bar then
    layout.set_options(state.input_win, { statusline = bar })
    state.footer_bar = bar
  end
end

local function mark_turn_seen(state, followed)
  local snapshot = state.snapshot
  if not snapshot or not snapshot.lastTurn or snapshot.busy or not valid(state) then return end
  if seen_turns[snapshot.id] == snapshot.lastTurn.index then return end
  local win = api.nvim_get_current_win()
  if win ~= state.chat_win and win ~= state.input_win then return end
  local bottom = api.nvim_buf_line_count(state.chat)
  if not followed and api.nvim_win_call(state.chat_win, function() return vim.fn.line("w$") end) < bottom then return end
  seen_turns[snapshot.id] = snapshot.lastTurn.index
end

local function observe_turn_done(state, snapshot)
  local index = snapshot.lastTurn and snapshot.lastTurn.index
  local previous = state.pending_turn_index or (state.snapshot.lastTurn and state.snapshot.lastTurn.index) or 0
  if index and index > previous then
    state.pending_turn_index = index
    state.completed_turns = (state.completed_turns or 0) + 1
  end
end

local function merge_snapshot(state, snapshot, follow)
  observe_turn_done(state, snapshot)
  local ticket = pending_sends[snapshot.id]
  local legacy_turn_done = (state.saw_busy or state.snapshot.busy) and not snapshot.busy
  if ticket then
    for index = ticket.after + 1, #snapshot.messages do
      local message = snapshot.messages[index]
      if message.role == "user" and message.text == ticket.text then
        ticket.seen = true
        break
      end
    end
    if ticket.seen then
      -- The broker can coalesce an entire fast turn to one final snapshot.
      if not snapshot.busy and not ticket.complete then legacy_turn_done, ticket.complete = true, true end
      if ticket.accepted then pending_sends[snapshot.id] = nil end
    end
  end
  local completed_turns = state.completed_turns or (not snapshot.lastTurn and legacy_turn_done and 1 or 0)
  state.saw_busy, state.pending_turn_index, state.completed_turns = nil, nil, nil
  state.snapshot = snapshot
  update_header(state)
  update_footer(state)
  if state.inspector then state.inspector.update(snapshot) end
  vim.b[state.input].chat_preview_commands = snapshot.commands or {}
  state.messages, state.legacy_timeline = {}, false
  for _, message in ipairs(snapshot.messages or {}) do
    state.messages[#state.messages + 1] = vim.tbl_extend("force", message, { agent = state.agent })
    if #(message.tools or {}) > 0 and not message.toolOffsets then state.legacy_timeline = true end
  end
  draw(state, follow)
  mark_turn_seen(state, follow)
  for _ = 1, completed_turns do
    api.nvim_exec_autocmds("User", { pattern = "AgentChatTurnDone", modeline = false, data = { session = snapshot.id } })
  end
end

function M.live_session()
  return active and active.snapshot
end

function M.session_closed(id)
  if active and active.snapshot and active.snapshot.id == id then close(active) end
  drafts[id] = nil
end

function M.hide_live()
  if not active or not (active.snapshot or active.loading or active.load_error) then return false end
  close(active)
  return true
end

function M.show_tools()
  local state = active
  if not state or not state.snapshot or not valid(state) then
    return vim.notify("先に :AgentChat を開いてください", vim.log.levels.WARN)
  end
  if state.inspector and layout.owns(state.inspector.win, state.inspector.buf) then
    return api.nvim_set_current_win(state.inspector.win)
  end
  state.inspector = tools.open(state.snapshot)
end

function M.show_context(origin)
  local state = active
  if not state or not state.snapshot or not valid(state) then
    return vim.notify("先に :AgentChat を開いてください", vim.log.levels.WARN)
  end
  local previous = state.context_view
  origin = origin or api.nvim_get_current_win()
  if previous then
    if layout.owns(origin, previous.buf) then origin = previous.origin end
    dismiss(previous.win, previous.buf, state.origin_buf)
    state.context_view = nil
  end
  if not api.nvim_win_is_valid(origin) or api.nvim_win_get_tabpage(origin) ~= api.nvim_get_current_tabpage() then
    origin = api.nvim_get_current_win()
  end
  local view = session_context.open(latest_snapshot(state), state.attachments)
  if not view then return end
  view.origin = origin
  state.context_view = view
  keymaps.apply("session_context", view.buf, {
    close = function()
      state.context_view = nil
      dismiss(view.win, view.buf, state.origin_buf)
      if api.nvim_win_is_valid(origin) and api.nvim_win_get_tabpage(origin) == api.nvim_get_current_tabpage() then
        api.nvim_set_current_win(origin)
      end
    end,
  })
end

function M.prepare_draft(lines, notice)
  local state = active
  if not state or not state.snapshot or not valid(state) then
    return vim.notify("先に :AgentChat を開いてください", vim.log.levels.WARN, { title = "AgentChat" })
  end
  local draft = table.concat(api.nvim_buf_get_lines(state.input, 0, -1, false), "\n")
  if #state.attachments > 0 or vim.trim(draft) ~= "" then
    return vim.notify("既存の下書きや添付を上書きしません。入力欄を空にしてから実行してください",
      vim.log.levels.WARN, { title = "AgentChat" })
  end
  api.nvim_buf_set_lines(state.input, 0, -1, false, lines)
  api.nvim_set_current_win(state.input_win)
  api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  if notice then vim.notify(notice, vim.log.levels.INFO, { title = "AgentChat" }) end
  return true
end

function M.prepare_chronicle()
  local state = active
  local function warn(message)
    vim.notify(message, vim.log.levels.WARN, { title = "Chronicle" })
  end
  if not state or not state.snapshot or not valid(state) then return warn("先に :AgentChat を開いてください") end
  local draft = table.concat(api.nvim_buf_get_lines(state.input, 0, -1, false), "\n")
  if #state.attachments > 0 or (vim.trim(draft) ~= "" and not chronicle.is_command(draft)) then
    return warn("既存の下書きや添付を上書きしません。入力欄を空にしてから実行してください")
  end
  if #(latest_snapshot(state).messages or {}) == 0 then return warn("このセッションにはまだ会話がありません") end
  api.nvim_buf_set_lines(state.input, 0, -1, false, chronicle.prompt())
  api.nvim_set_current_win(state.input_win)
  api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  vim.notify("分析指示を下書きに入れました。確認後、Normal の Enter で送信してください", vim.log.levels.INFO, { title = "Chronicle" })
end

function M.attach(attachment)
  local state = active
  if not state or not state.snapshot or not valid(state) then return end
  if not require("agent_chat.integrations.buffer_context").can_share_code() then
    return vim.notify("コード共有の設定が無効です", vim.log.levels.WARN, { title = "AgentChat" })
  end
  state.attachments[#state.attachments + 1] = attachment
  api.nvim_set_current_win(state.input_win)
  draw(state, true)
end

function M.open(snapshot, loading_backend)
  if vim.o.columns < 52 or vim.o.lines < 20 then
    vim.notify("AgentChat: ウィンドウを広げてください", vim.log.levels.WARN)
    return
  end
  if active then close(active) end
  for name, style in pairs(palette) do api.nvim_set_hl(0, "ChatPreview" .. name, style) end
  local live = snapshot ~= nil or loading_backend ~= nil
  local agent = ((snapshot and snapshot.backend or loading_backend) == "opencode") and "OpenCode" or "Pi"
  local state = {
    messages = live and {} or seed(), chat = scratch(true), input = scratch(false), header = scratch(true),
    agent = agent, snapshot = snapshot, loading = loading_backend ~= nil, attachments = {}, expanded = {},
    origin_win = api.nvim_get_current_win(), origin_buf = api.nvim_get_current_buf(),
  }
  active = state
  local ok, err = pcall(function()
    state.chat_win = layout.right(state.chat)
    state.header_win = layout.header(state.header, state.chat_win)
    vim.bo[state.header].filetype = "chat_preview_header"
    update_header(state)
    state.input_win = layout.input(state.input, state.chat_win)
  end)
  if not ok then
    close(state)
    vim.notify("AgentChat: 分割ウィンドウを開けませんでした: " .. tostring(err), vim.log.levels.WARN)
    return
  end
  vim.bo[state.chat].filetype = "chat_preview_transcript"
  vim.bo[state.input].filetype = "chat_preview_input"
  layout.configure(state.chat_win, "ChatPreviewSurface", false)
  layout.configure(state.input_win, "ChatPreviewComposer", true)
  layout.set_options(state.chat_win, {
    statusline = layout.bar(live and " Tab 切替 · Enter 操作 · gl 履歴 · gO 操作 "
      or " Tab 切替 · Enter 詳細 · Esc 閉じる ", "ChatPreviewFooter") .. "%<",
    winbar = "",
  })
  update_footer(state)
  local function at_bottom()
    return api.nvim_win_get_cursor(state.chat_win)[1] == api.nvim_buf_line_count(state.chat)
  end
  local transport
  local function connect(current)
    pending_enqueues.observe(current)
    snapshot, state.snapshot = current, current
    state.custom_title = session_titles.get(current) or false
    state.project_paths = current.backend == "pi" and project_context.discover(current.cwd) or nil
    local draft = drafts[current.id]
    if draft then
      drafts[current.id] = nil
      state.attachments = draft.attachments
      local typed = api.nvim_buf_get_lines(state.input, 0, -1, false)
      local has_saved = #draft.lines > 1 or draft.lines[1] ~= ""
      if #typed == 1 and typed[1] == "" then
        api.nvim_buf_set_lines(state.input, 0, -1, false, draft.lines)
      elseif has_saved then
        -- Keep the current cursor and the text entered while loading.
        local suffix = vim.list_extend({ "" }, draft.lines)
        api.nvim_buf_set_lines(state.input, -1, -1, false, suffix)
      end
    end
    state.draft_ready = true
    transport = require("agent_chat.integrations.broker_client")
    state.reconnect_ticket = 0
    state.reconnect = function()
      if not valid(state) or not state.offline or state.reconnecting then return end
      state.reconnect_ticket = state.reconnect_ticket + 1 -- Invalidate any queued automatic attempt.
      state.reconnecting = true
      draw(state, at_bottom())
      transport.request("open", { session = snapshot.id, backend = snapshot.backend, cwd = snapshot.cwd }, function(err, current)
        if not valid(state) then return end
        state.reconnecting = nil
        state.offline = err
        if err then
          draw(state, at_bottom())
        else
          state.auto_reconnect_after = vim.uv.hrtime() + reconnect_cooldown_ns
          -- The open reply supersedes any frames received before it.
          state.pending_snapshot = nil
          pending_enqueues.observe(current)
          merge_snapshot(state, current, at_bottom())
        end
      end, { existing_only = true })
    end
    state.unsubscribe = transport.subscribe(function(update, disconnect)
      if not valid(state) then return end
      if not update and disconnect then
        local first = not state.offline
        state.offline = disconnect
        state.pending_snapshot = nil
        draw(state, at_bottom())
        -- Reattach to this session only; never replay a prompt or permission reply.
        if first and vim.uv.hrtime() >= (state.auto_reconnect_after or 0) then
          local ticket = state.reconnect_ticket
          vim.defer_fn(function()
            if ticket == state.reconnect_ticket then state.reconnect() end
          end, 200)
        end
      elseif update and update.id == snapshot.id then
        if update.closed then return M.session_closed(update.id) end
        -- Observe completions before the redraw timer can coalesce successive turns.
        observe_turn_done(state, update)
        state.saw_busy = state.saw_busy or update.busy
        state.pending_snapshot = update
        local previous = state.snapshot
        local last_message = update.messages and update.messages[#update.messages]
        -- Stream redraws rewrap the growing reply on Neovim's input thread.
        -- Give the composer more time without delaying turn/queue/approval changes.
        local typing_stream = api.nvim_get_current_win() == state.input_win
          and api.nvim_get_mode().mode:sub(1, 1) == "i"
          and previous.busy and update.busy and last_message and last_message.streaming
          and not state.pending_turn_index and update.queueRevision == previous.queueRevision
          and update.queuePaused == previous.queuePaused and update.error == previous.error
          and vim.deep_equal(update.permissions, previous.permissions)
        local delay = typing_stream and 150 or 50
        local scheduled = state.redraw_timer
        if scheduled and scheduled.delay <= delay then return end
        local ticket = { delay = delay }
        state.redraw_timer = ticket
        vim.defer_fn(function()
          if state.redraw_timer ~= ticket then return end
          state.redraw_timer = nil
          local latest = state.pending_snapshot
          state.pending_snapshot = nil
          if latest and valid(state) and not state.offline then merge_snapshot(state, latest, at_bottom()) end
        end, delay)
      end
    end)
    merge_snapshot(state, snapshot, true)
  end
  if snapshot then
    connect(snapshot)
  else
    if not live then api.nvim_buf_set_lines(state.input, 0, -1, false, { "もう少し詳しく教えて。" }) end
    draw(state, false)
  end

  local function send()
    if not valid(state) or (live and not snapshot) then return end
    local lines = api.nvim_buf_get_lines(state.input, 0, -1, false)
    local text = table.concat(lines, "\n")
    if live and chronicle.is_command(text) then return M.prepare_chronicle() end
    if state.offline then
      return vim.notify("再接続してから送信してください。下書きは保持しています", vim.log.levels.WARN, { title = "AgentChat" })
    end
    local current = latest_snapshot(state)
    local enqueue = current and (current.busy or #(current.queue or {}) > 0 or pending_enqueues.has_pending(current.id))
    local backend_text = current and commands.to_backend(text, current.commands) or text
    local name = text:match("^[ \t]*\\(%S+)")
    local plan_command = current and current.backend == "pi" and (name == "planon" or name == "planoff")
    if plan_command then
      local hint
      if backend_text == text then
        hint = "この Pi セッションでは Plan mode コマンドが利用できません。下書きは保持しています"
      elseif enqueue or busy(state) or #state.attachments > 0 then
        hint = "Plan mode は応答・送信待ち・添付がない状態で切り替えてください"
      end
      if hint then return vim.notify(hint, vim.log.levels.WARN, { title = "AgentChat" }) end
    end
    -- An outstanding send alone is not broker-confirmed activity. Until it
    -- shows up in a snapshot, keep the draft rather than sending it again.
    if not enqueue and busy(state) then return end
    if vim.trim(text) == "" and #state.attachments == 0 then return end
    if #state.attachments > 0 and not require("agent_chat.integrations.buffer_context").can_share_code() then
      return vim.notify("コード共有が無効です。添付を外してから送信してください", vim.log.levels.WARN, { title = "AgentChat" })
    end
    if snapshot then
      local attachments = state.attachments
      local parts, labels, offsets = { backend_text }, {}, {}
      local bytes = #parts[1]
      for _, attachment in ipairs(attachments) do
        local part = attachment.label:gsub("%c", " ") .. "\n" .. attachment.text
        parts[#parts + 1], labels[#labels + 1], offsets[#offsets + 1] = part, attachment.label, bytes
        bytes = bytes + 2 + #part -- the two newlines inserted by table.concat
      end
      local id = current.id
      local ticket = { lines = lines, attachments = attachments, text = table.concat(parts, "\n\n") }
      local finish_enqueue
      if enqueue then
        finish_enqueue = pending_enqueues.begin(transport, id)
      else
        if not plan_command and vim.g.agent_chat_auto_snapshot ~= false then
          local snap = ai_review.snapshot_before_turn(id, text, { cwd = current.cwd })
          if snap then state.last_snapshot = snap end
        end
        ticket.after = #current.messages
        pending_sends[id] = ticket
      end
      state.attachments = {}
      api.nvim_buf_set_lines(state.input, 0, -1, false, { "" })
      draw(state, true)
      transport.request(enqueue and "enqueue" or "send", {
        session = id, text = ticket.text, attachmentLabels = #labels > 0 and labels or nil,
        attachmentOffsets = #offsets > 0 and offsets or nil,
      }, function(err, result)
        if finish_enqueue then finish_enqueue(err, result) end
        if err then
          if not enqueue then pending_sends[id] = nil end
          restore_draft(id, ticket)
          local hint = "下書きを保持しました。"
          if ticket.seen or vim.startswith(err, "Chat broker: ") then
            hint = hint .. (enqueue and "再送前に送信待ちと履歴を確認してください。" or "再送前に履歴を確認してください。")
          end
          vim.notify(err .. "\n" .. hint, vim.log.levels.ERROR, { title = "AgentChat" })
        elseif not enqueue then
          -- An ACK alone is not enough to clear the busy state: the snapshot
          -- that reflects the submitted prompt may still be queued for redraw.
          ticket.accepted = true
          if ticket.seen then pending_sends[id] = nil end
        end
        local current = composer_for(id)
        if current and valid(current) then
          draw(current, api.nvim_win_get_cursor(current.chat_win)[1] == api.nvim_buf_line_count(current.chat))
        end
      end)
      return
    end
    local ticket = {}
    state.waiting = ticket
    local time = os.date("%H:%M")
    state.messages[#state.messages + 1] = { role = "user", time = time, text = text }
    update_header(state)
    api.nvim_buf_set_lines(state.input, 0, -1, false, { "" })
    draw(state, true)
    vim.defer_fn(function()
      if not valid(state) or state.waiting ~= ticket then return end
      local follow = at_bottom()
      state.waiting = nil
      state.messages[#state.messages + 1] = { role = "assistant", time = time, text = "これはプレビューのダミー応答です。\n入力欄は独立しているので、次のメッセージを書き続けられます。" }
      draw(state, follow)
    end, 950)
  end
  local function stop()
    if snapshot then
      if not state.offline and busy(state) then
        transport.request("cancel", { session = snapshot.id }, function(err)
          if err then vim.notify(err, vim.log.levels.ERROR, { title = "AgentChat" }) end
        end)
      end
      return
    end
    if not state.waiting then return end
    state.waiting = nil
    state.messages[#state.messages + 1] = { role = "assistant", time = os.date("%H:%M"), text = "応答を停止しました。" }
    draw(state, true)
  end
  local pane_actions = {
    close = function() close(state) end,
    switch_pane = function()
      api.nvim_set_current_win(api.nvim_get_current_win() == state.input_win and state.chat_win or state.input_win)
    end,
    stop = stop,
  }
  if live then
    pane_actions.switch_backend = function()
      if not state.snapshot then return end
      vim.ui.select({ "pi", "opencode" }, { prompt = "AgentChat バックエンド" }, function(backend)
        if backend and backend ~= state.snapshot.backend then require("agent_chat.ui.sessions").open(backend) end
      end)
    end
    pane_actions.show_tools = M.show_tools
    pane_actions.open_actions = function()
      if state.snapshot then require("agent_chat.ui.actions").open() end
    end
  end
  keymaps.apply("input", state.input, vim.tbl_extend("force", pane_actions, { send = send }))
  keymaps.apply("transcript", state.chat, vim.tbl_extend("force", pane_actions, {
    focus_input = function()
      if not valid(state) then return false end
      api.nvim_set_current_win(state.input_win)
      return true
    end,
    open_link = function()
      local pos = api.nvim_win_get_cursor(state.chat_win)
      local row = state.marks[pos[1]]
      for _, span in ipairs(row and row.spans or {}) do
        if span.url and pos[2] >= span.start and pos[2] < span.finish then
          local _, err = vim.ui.open(span.url)
          if err then vim.notify(err, vim.log.levels.WARN, { title = "AgentChat" }) end
          return
        end
      end
    end,
    activate_row = function()
      local row = api.nvim_win_get_cursor(state.chat_win)[1]
      local action = state.row_actions[row]
      if action then return action() end
      local target = state.turn_at[row]
      if target then
        local folds = vim.tbl_extend("force", {}, state.expanded[target.turn] or {})
        folds[target.key] = not folds[target.key] or nil
        state.expanded[target.turn] = folds
        draw(state, false)
      end
    end,
  }))
  state.group = api.nvim_create_augroup("ChatPreviewWindows", { clear = true })
  local function check_windows()
    vim.schedule(function()
      if active == state and not valid(state) then close(state) end
    end)
  end
  api.nvim_create_autocmd("WinClosed", {
    group = state.group, pattern = { tostring(state.header_win), tostring(state.chat_win), tostring(state.input_win) },
    callback = check_windows,
  })
  for _, buf in ipairs({ state.header, state.chat, state.input }) do
    api.nvim_create_autocmd({ "BufLeave", "BufWinLeave" }, { group = state.group, buffer = buf, callback = check_windows })
    api.nvim_create_autocmd({ "WinEnter", "CursorMoved" }, {
      group = state.group, buffer = buf, callback = function() mark_turn_seen(state) end,
    })
  end
  api.nvim_create_autocmd("BufWinEnter", {
    group = state.group,
    callback = function() if active == state and not valid(state) then check_windows() end end,
  })
  api.nvim_create_autocmd("WinResized", {
    group = state.group,
    callback = function()
      if valid(state) and state.width ~= api.nvim_win_get_width(state.chat_win) then
        update_header(state)
        update_footer(state)
        draw(state, api.nvim_win_get_cursor(state.chat_win)[1] == api.nvim_buf_line_count(state.chat))
      end
    end,
  })
  if loading_backend then
    return function(err, current)
      if not valid(state) or not state.loading then return false end
      state.loading = false
      if err then
        state.load_error = tostring(err)
        update_header(state)
        draw(state, true)
        return false
      end
      connect(current)
      return true
    end, function() return valid(state) and state.loading end
  end
end

return M
