-- nvim --headless -u NONE -i NONE -l test/agent_chat_session_context.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api = vim.api
vim.o.columns, vim.o.lines = 92, 40

local receiver
package.loaded["agent_chat.integrations.broker_client"] = {
  subscribe = function(callback)
    receiver = callback
    return function() receiver = nil end
  end,
  request = function(method) error("Context view made an IPC request: " .. method) end,
}
vim.cmd.runtime("plugin/agent_chat.lua")
local ui = require("agent_chat")
local function key(input) api.nvim_feedkeys(vim.keycode(input), "mx", false) end
local function content(buf)
  return table.concat(api.nvim_buf_get_lines(buf or 0, 0, -1, false), "\n")
end
local function contains(text, fragment)
  assert(text:find(fragment, 1, true), fragment .. " not found in\n" .. text)
end
local function excludes(text, fragment)
  assert(not text:find(fragment, 1, true), fragment .. " should not appear in\n" .. text)
end
local function snapshot(id, fields)
  return vim.tbl_extend("force", { id = id, backend = "pi", cwd = "/reported/workspace", messages = {} }, fields or {})
end

local editor = api.nvim_get_current_win()
ui.open(snapshot("before-keymap-setup"))
vim.cmd.AgentChatContext()
assert(#api.nvim_buf_get_keymap(0, "n") == 0, "the plugin must not register close keys itself")
assert(ui.hide_live() and #api.nvim_tabpage_list_wins(0) == 1 and api.nvim_get_current_win() == editor)

test.setup_buffer_keymaps()
local history = {
  { role = "user", time = "12:00", text = "sent body", attachmentLabels = { "sent label" } },
  { role = "user", time = "履歴", text = "File: not-reported.lua\nlegacy prompt body" },
  { role = "assistant", time = "12:01", text = "reply body", attachmentLabels = { "non-user label" }, tools = {
    { id = "read1", kind = "read", target = "src/reported.lua", details = { "tool contents" } },
    { id = "read2", title = "READ_TEXT_FILE", target = "/other/reported.txt", status = "failed" },
    { id = "read3", title = "Read", target = "src/reported.lua" },
    { id = "read4", kind = "read", title = "read guessed-from-title.txt", details = { "guessed-from-output.txt" } },
    { id = "edit", kind = "edit", target = "src/not-read.lua" },
    { id = "read5", kind = "read", target = "AGENTS.md", status = "completed" },
  }, toolOffsets = { 0, 0, 0, 0, 0, 0 } },
}
local initial = snapshot("metadata", { usage = { model = "old-model" }, messages = history })
ui.open(initial)
local composer = api.nvim_get_current_win()
ui.attach({ label = "draft\nlabel", text = "draft attachment body" })
api.nvim_set_current_line("draft prompt body")
key("<Tab>")
local transcript = api.nvim_get_current_win()
local header = assert(vim.iter(api.nvim_tabpage_list_wins(0)):find(function(win)
  return vim.bo[api.nvim_win_get_buf(win)].filetype == "chat_preview_header"
end))
contains(vim.wo[header].winbar, "old-model")
local pick_context
vim.ui.select = function(items, opts, done)
  for _, item in ipairs(items) do
    if opts.format_item(item) == "セッションコンテキスト" then
      pick_context = function() done(item) end
      return
    end
  end
  error("Session context is missing from the action picker")
end
key("gO")
assert(pick_context, "gO must open the action picker")
local current = snapshot(initial.id, {
  title = "Updated chat title", usage = { model = "provider/reported-model", used = 0, size = 8192 }, messages = history,
  queue = { { id = "queued", heading = "queue heading", text = "queue body", attachmentLabels = { "queued label" } } },
})
receiver(current)
assert(ui.live_session().usage.model == "old-model", "new snapshot has not rendered yet")
api.nvim_set_current_win(editor) -- The picker need not restore its origin before invoking the callback.
pick_context()
local panel, panel_buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
assert(api.nvim_win_get_config(panel).relative == "" and #api.nvim_tabpage_list_wins(0) == 5)
assert(api.nvim_win_get_position(panel)[1] > api.nvim_win_get_position(composer)[1])
assert(vim.bo.filetype == "agent_chat_session_context" and vim.bo.readonly and not vim.bo.modifiable)
local text = content()
contains(text, "スナップショット")
contains(text, "cwd: /reported/workspace")
contains(text, "モデル（バックエンド報告）: provider/reported-model")
contains(text, "コンテキスト使用量（バックエンド報告）: 0/8192(0%) tokens")
contains(text, "下書きの添付ラベル（未送信）\n  - draft label\n\n送信キューの添付ラベル（待機中）\n  - queued label")
contains(text, "履歴の添付ラベル（送信済み）\n  - sent label")
contains(text, "プロジェクト指示（AGENTS.md など・バックエンドの自動読み込み）\n  未確認（読み込み状況の報告なし。上の添付や下の Read 履歴とは別です）")
contains(text, "読み取り履歴。現在のコンテキストを保証しません）\n  - src/reported.lua\n  - /other/reported.txt\n  - AGENTS.md")
assert(select(2, text:gsub("src/reported%.lua", "")) == 1, "duplicate reads should only list the path once")
contains(text, "指示・システムプロンプト・選択された Skill・圧縮後の実プロンプト")
for _, fragment in ipairs({ "old-model", "body", "tool contents", "queue heading", "src/not-read.lua",
    "not-reported.lua", "non-user label", "guessed-from-title.txt", "guessed-from-output.txt" }) do
  excludes(text, fragment)
end
local next_snapshot = vim.deepcopy(current)
local long_prompt = "日本語で " .. ("長い依頼"):rep(7) .. "。"
local prompt_body = "\n  " .. long_prompt .. "\n本文の2行目"
next_snapshot.messages[#history + 1] = {
  role = "user", time = "12:02", text = prompt_body .. "\n\nprivate label\nprivate attachment",
  attachmentOffsets = { #prompt_body },
}
next_snapshot.messages[#history + 2] = { role = "assistant", time = "12:02", text = "Streaming response", streaming = true }
next_snapshot.usage.model = "after-open"
next_snapshot.usage.used = 4096
next_snapshot.piContextPaths = { "/reported/workspace/AGENTS.md", "/home/reported/CLAUDE.md" }
receiver(next_snapshot)
assert(vim.wait(1000, function() return ui.live_session().usage.model == "after-open" end))
assert(content() == text, "an already open view should remain a static snapshot")
contains(vim.wo[header].winbar, "after-open")
local header_buf = api.nvim_win_get_buf(header)
assert(api.nvim_buf_get_lines(header_buf, 0, 1, false)[1] == " Pi / Updated chat title")
local bubble = api.nvim_buf_get_lines(header_buf, 1, 4, false)
assert(vim.trim(bubble[1]) == "あなた  ·  12:02")
contains(bubble[2], "日本語で")
assert(vim.endswith(vim.trim(bubble[3]), "…") and vim.fn.strdisplaywidth(bubble[3]) <= api.nvim_win_get_width(header))
excludes(content(header_buf), "private attachment")
excludes(content(header_buf), "queue heading")
excludes(content(header_buf), "draft prompt")
contains(content(header_buf), "tokens: 4.1k/8.2k(50%)")
assert(api.nvim_win_get_height(header) > 2, "narrow panes should keep metrics visible below the title")
local function footer_text()
  return api.nvim_eval_statusline(vim.wo[composer].statusline, { winid = composer }).str
end
local narrow_footer = footer_text()
contains(narrow_footer, "after-open, all: 未報告")
key("q")
assert(api.nvim_get_current_win() == transcript and not api.nvim_win_is_valid(panel) and not api.nvim_buf_is_valid(panel_buf))
assert(content(api.nvim_win_get_buf(composer)) == "draft prompt body", "viewing context must not alter the draft")
vim.o.columns = 160
api.nvim_win_set_width(transcript, 115)
api.nvim_exec_autocmds("WinResized", {})
local rendered_bar = api.nvim_eval_statusline(vim.wo[header].winbar, { winid = header, use_winbar = true }).str
assert(rendered_bar:match("^ +after%-open.*tokens: 4%.1k/8%.2k%(50%%%) $"), rendered_bar)
assert(vim.trim(footer_text()) == vim.trim(rendered_bar), "wide footer should show the full header summary")
assert(api.nvim_win_get_height(header) == 5, content(header_buf))
local wide_prompt = api.nvim_buf_get_lines(header_buf, 2, 3, false)[1]
assert(#vim.trim(wide_prompt) > #vim.trim(bubble[2]), wide_prompt)
local attachment_only = vim.deepcopy(next_snapshot)
attachment_only.messages[#attachment_only.messages + 1] = {
  role = "user", time = "12:03", text = "\n\nprivate label\nprivate attachment", attachmentOffsets = { 0 },
}
receiver(attachment_only)
assert(vim.wait(1000, function() return ui.live_session() == attachment_only end))
assert(vim.trim(api.nvim_buf_get_lines(header_buf, 2, 3, false)[1]) == "（添付のみ）")
excludes(content(header_buf), "private attachment")

api.nvim_win_set_width(transcript, 32)
api.nvim_exec_autocmds("WinResized", {})
local paid = vim.deepcopy(attachment_only)
paid.usage.model = "provider/organization/actual-chat-model"
paid.usage.cost = { amount = 0.12, currency = "USD" }
receiver(paid)
assert(vim.wait(1000, function() return ui.live_session() == paid end))
local compact_footer = footer_text()
contains(compact_footer, "actual")
contains(compact_footer, "all: $0.12")
excludes(compact_footer, "provider/")
contains(vim.wo[header].winbar, paid.usage.model)
vim.o.laststatus = 3 -- The receipt belongs to the transcript, not the statusline.
local transcript_buf = api.nvim_win_get_buf(transcript)
local function receipt_after(fragment)
  local rows = api.nvim_buf_get_lines(transcript_buf, 0, -1, false)
  for index, row in ipairs(rows) do
    if row:find(fragment, 1, true) then return rows[index + 1] end
  end
  error("Missing reply: " .. fragment)
end
local receipt = receipt_after("Streaming response")
contains(receipt, "actual")
contains(receipt, "all: $0.12")
assert(vim.fn.strdisplaywidth(receipt) == api.nvim_win_get_width(transcript) - 2, receipt)
assert(select(2, content(transcript_buf):gsub("all:", "")) == 1, "only the latest reply gets a receipt")
local with_turn_cost = vim.deepcopy(paid)
for index = #with_turn_cost.messages, 1, -1 do
  if with_turn_cost.messages[index].role == "assistant" then
    with_turn_cost.messages[index].turnCost = { amount = 0.03, currency = "USD" }
    break
  end
end
receiver(with_turn_cost)
assert(vim.wait(1000, function() return ui.live_session() == with_turn_cost end))
local turn_receipt = receipt_after("Streaming response")
contains(turn_receipt, "turn: $0.03")
contains(footer_text(), "all: $0.12")
contains(content(header_buf), "all: $0.12")
receiver(attachment_only)
assert(vim.wait(1000, function() return ui.live_session() == attachment_only end))
contains(receipt_after("Streaming response"), "all: 未報告")

api.nvim_set_current_win(composer)
vim.cmd.AgentChatContext()
contains(content(), "after-open")
contains(content(), "自動読み込み）\n  - /reported/workspace/AGENTS.md\n  - /home/reported/CLAUDE.md")
excludes(content(), "未確認（読み込み状況の報告なし")
vim.cmd.AgentChatContext() -- Refresh explicitly, without leaving an extra split or changing the return pane.
assert(#api.nvim_tabpage_list_wins(0) == 5)
key("<Esc>")
assert(api.nvim_get_current_win() == composer)

vim.cmd.AgentChatContext()
local switched_panel, switched_buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
ui.open(snapshot("other-session", { piContextPaths = {}, usage = { size = 2048 },
  configOptions = { { id = "model", currentValue = "not-usage" } } }))
assert(not api.nvim_win_is_valid(switched_panel) and not api.nvim_buf_is_valid(switched_buf))
assert(#api.nvim_tabpage_list_wins(0) == 4, "switching sessions must not leave the old context split behind")
vim.cmd.AgentChatContext()
text = content()
contains(text, "モデル（バックエンド報告）: 未報告")
contains(text, "コンテキスト使用量（バックエンド報告）: 未報告/2048 tokens")
contains(text, "下書きの添付ラベル（未送信）\n  なし")
contains(text, "履歴の添付ラベル（送信済み）\n  報告されたラベルなし")
contains(text, "報告された対象パスなし")
contains(text, "自動読み込み）\n  なし（Pi がターン開始時に報告）")
excludes(text, "not-usage")
assert(ui.hide_live() and api.nvim_get_current_win() == editor and #api.nvim_tabpage_list_wins(0) == 1)
local root = vim.fn.tempname()
local agent = vim.fs.joinpath(root, "agent")
local workspace = vim.fs.joinpath(root, "project")
local nested = vim.fs.joinpath(workspace, "nested")
for _, dir in ipairs({ agent, nested }) do vim.fn.mkdir(dir, "p") end
local function rule(dir, name)
  local path = vim.fs.joinpath(dir, name)
  assert(vim.fn.writefile({ "must not appear in the context view" }, path) == 0)
  return path
end
local personal = rule(agent, "AGENTS.md")
local replaced = rule(workspace, "AGENTS.md")
local override = rule(workspace, "AGENTS.override.md")
local nested_rule = rule(nested, "CLAUDE.md")
local previous_agent = vim.env.PI_CODING_AGENT_DIR
vim.env.PI_CODING_AGENT_DIR = agent
local local_snapshot = snapshot("local-detection", { cwd = nested })
ui.open(local_snapshot)
key("<Tab>")
contains(content(), "指示（自動検出）: CLAUDE.md")
contains(content(), "AGENTS.override.md")
excludes(content(), "must not appear")
key("<Tab>")
vim.cmd.AgentChatContext()
text = content()
contains(text, "AgentChat のローカル検出）\n  - " .. personal)
contains(text, "  - " .. override .. "\n  - " .. nested_rule)
excludes(text, "  - " .. replaced .. "\n")
excludes(text, "照合")
excludes(text, "must not appear")
key("q")
local reported_only = vim.fs.joinpath(nested, "AGENTS.md")
receiver(vim.tbl_extend("force", local_snapshot, { piContextPaths = { personal, override, reported_only } }))
vim.cmd.AgentChatContext()
text = content()
contains(text, "照合: AgentChat のローカル検出にのみあるパス\n  - " .. nested_rule)
contains(text, "照合: Pi の報告にのみあるパス\n  - " .. reported_only)
assert(ui.hide_live())
vim.env.PI_CODING_AGENT_DIR = previous_agent
vim.fn.delete(root, "rf")
print("AgentChat session context: local instruction discovery, Pi comparison, metadata-only snapshots and close focus passed")
