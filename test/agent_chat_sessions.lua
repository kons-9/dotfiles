-- nvim --headless -u NONE -i NONE -l test/agent_chat_sessions.lua
local api = vim.api
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
test.setup_global_keymaps()
test.setup_buffer_keymaps()
vim.o.columns, vim.o.lines = 100, 34

local requests = {}
local transport = require("agent_chat.integrations.broker_client")
transport.request = function(method, params, callback)
  requests[#requests + 1] = { method = method, params = params, reply = callback }
end

local function key(keys) api.nvim_feedkeys(vim.keycode(keys), "mx", false) end
local function lines() return api.nvim_buf_get_lines(0, 0, -1, false) end
local function contains(str, fragment) assert(str:find(fragment, 1, true), str) end
local function badges(row, expected)
  local ns = api.nvim_get_namespaces().AgentChatSessionStatus
  local marks = api.nvim_buf_get_extmarks(0, ns, { row - 1, 0 }, { row - 1, -1 }, { details = true })
  assert(#marks == #expected, vim.inspect(marks))
  for i, mark in ipairs(marks) do
    local col, details = mark[3], mark[4]
    assert(details.hl_group == expected[i][2], vim.inspect(mark))
    assert(lines()[row]:sub(col + 1, details.end_col) == expected[i][1], vim.inspect(mark))
  end
end
local dir = vim.fs.normalize(vim.fn.getcwd())
local first = {
  id = "first", backend = "pi", cwd = dir, title = "First live chat", busy = true,
  lastPromptAt = 1700000005000,
  usage = { model = "google/gemini-4-neon", used = 110000, size = 1100000 }, latestPrompt = "Latest request",
}
local second = {
  id = "second", backend = "pi", cwd = dir, title = "Second live chat", piSessionId = "second-archive",
  lastPromptAt = 1700000000000,
  lastTurn = { index = 1, outcome = "done", finishedAt = 1700000000000 },
}
local history = { sessionId = "archive", title = "Archived chat", updatedAt = "2023-11-14T22:13:10.000Z" }

key(" cS")
local win = api.nvim_get_current_win()
assert(#api.nvim_list_wins() == 2 and requests[1].method == "list" and requests[1].params.includeUsage)
assert(api.nvim_win_get_config(win).relative == "" and not vim.bo.modifiable)
for _, binding in ipairs({ "d", "D" }) do
  assert(vim.fn.maparg(binding, "n", false, true).buffer == 1, binding .. " should be available in the workspace list")
end
contains(lines()[1], "ロード中")
key("<CR>") -- The loading row cannot be selected.
key(" cS") -- Repeated presses reuse the active picker.
assert(api.nvim_get_current_win() == win and #requests == 1)

requests[1].reply(nil, { first, second })
assert(requests[2].method == "pi_sessions" and requests[2].params.workspacePicker)
assert(lines()[1] == "▶ 実行中: Pi(10%/1.1M) First live chat ← Latest request", lines()[1])
contains(lines()[3], "Pi の履歴をロード中")
badges(1, { { "▶ 実行中", "DiagnosticInfo" } })
badges(2, { { "✓ 完了", "DiagnosticOk" }, { "● 未確認", "DiagnosticHint" } })
badges(3, {})
key("2j")
assert(api.nvim_win_get_cursor(win)[1] == 2, "the loading notice is not a candidate")
key("gj")
assert(api.nvim_win_get_cursor(win)[1] == 2, "gj stops at the last candidate")
requests[2].reply(nil, { history, { sessionId = "second-archive", title = "Duplicate" } })
assert(api.nvim_win_get_cursor(win)[1] == 2 and #lines() == 3)
contains(lines()[3], "Archived chat")
contains(lines()[3], "11/14 22:13")
badges(2, { { "✓ 完了", "DiagnosticOk" }, { "● 未確認", "DiagnosticHint" } })
badges(3, { { "≡ 履歴", "Comment" } })
api.nvim_win_set_cursor(win, { 3, 0 })
key("2gk")
assert(api.nvim_win_get_cursor(win)[1] == 1, "gk should accept a count")
key("q")

key(" cS")
requests[3].reply(nil, { first })
key("<CR>") -- Open a live chat without waiting for the history request.
assert(requests[5].method == "open" and requests[5].params.session == first.id)
assert(vim.bo.filetype == "chat_preview_input")
local composer = api.nvim_get_current_win()
requests[4].reply(nil, { history }) -- Late history cannot reopen the picker or steal focus.
assert(api.nvim_get_current_win() == composer and #api.nvim_list_wins() == 4)
key("<Esc>")

key(" cS")
requests[6].reply(nil, {})
requests[7].reply("test history error")
contains(lines()[1], "test history error")
key("<Esc>")

key(" cS")
key("q")
requests[8].reply(nil, { first })
assert(#requests == 8 and #api.nvim_list_wins() == 1)
local picker = require("agent_chat.ui.session_picker").open(function() end)
local item = vim.deepcopy(second)
item.lastTurn.outcome = "cancelled"
picker.update({ item })
badges(1, { { "■ 停止", "DiagnosticWarn" }, { "● 未確認", "DiagnosticHint" } })
item.lastTurn.outcome = "error"
item.lastTurn.index = 0 -- No unseen turn.
picker.update({ item })
badges(1, { { "✗ 失敗", "DiagnosticError" } })
picker.update({}, "ロード中…")
badges(1, {})
key("q")
local function request(method)
  local latest = requests[#requests]
  assert(latest.method == method, vim.inspect(latest))
  return latest
end

key(" cS")
local bottom = api.nvim_get_current_win()
request("list").reply(nil, { first, second })
local old_history = request("pi_sessions")
key("<C-l>")
local refreshed = vim.tbl_extend("force", first, {
  busy = false, lastTurn = second.lastTurn, usage = { model = "google/gemini-4-neon", used = 275000, size = 1100000 },
})
request("list").reply(nil, { refreshed, second })
request("pi_sessions").reply(nil, { history })
old_history.reply(nil, { { sessionId = "stale", title = "Stale history" } })
assert(api.nvim_get_current_win() == bottom and #lines() == 3)
contains(lines()[1], "Pi(25%/1.1M)")
assert(not lines()[3]:find("Pi(", 1, true), "archived chats must not show token usage")
badges(1, { { "✓ 完了", "DiagnosticOk" }, { "● 未確認", "DiagnosticHint" } })
contains(lines()[3], "Archived chat")
api.nvim_win_set_cursor(bottom, { 3, 0 })
key("<C-l>")
request("list").reply(nil, { second })
request("pi_sessions").reply(nil, { history })
assert(api.nvim_win_get_cursor(bottom)[1] == 2 and not vim.bo.modifiable)
contains(lines()[2], "Archived chat")

key(" cs")
local right = api.nvim_get_current_win()
assert(right ~= bottom and #api.nvim_list_wins() == 3)
assert(api.nvim_win_get_config(right).relative == "" and api.nvim_win_get_position(right)[2] > 0)
assert(api.nvim_win_get_width(right) == 30, "the Active sidebar should take less width than the chat")
local live = request("list")
assert(live.params.includeUsage)
local count = #requests
live.reply(nil, {
  first, second,
  { id = "child", backend = "pi", cwd = dir, busy = true, subagent = true },
  { id = "other", backend = "pi", cwd = dir .. "/other", busy = true },
})
assert(#requests == count and #lines() == 4 and not vim.bo.modifiable)
assert(lines()[1] == "▶ 実行中: gemini-4-neon(10%/1.1M)", lines()[1])
assert(lines()[2] == "First live chat", lines()[2])
contains(lines()[3], "● 未確認 ")
assert(lines()[4] == "Second live chat", lines()[4])
for _, motion in ipairs({ "j", "gj" }) do
  api.nvim_win_set_cursor(right, { 1, 0 })
  key(motion)
  assert(api.nvim_win_get_cursor(right)[1] == 3, motion .. " should move to the next session card")
end
for _, motion in ipairs({ "k", "gk" }) do
  api.nvim_win_set_cursor(right, { 4, 0 })
  key(motion)
  assert(api.nvim_win_get_cursor(right)[1] == 1, motion .. " should move to the previous session card")
end
key(" cS")
assert(api.nvim_get_current_win() == bottom)
key(" cs")
assert(api.nvim_get_current_win() == right and #requests == count)
key("<C-l>")
local stale_live = request("list")
key("<C-l>")
request("list").reply(nil, { refreshed })
stale_live.reply(nil, { first, second })
assert(api.nvim_get_current_win() == right and #lines() == 2)
contains(lines()[1], "gemini-4-neon(25%/1.1M)")
badges(1, { { "● 未確認", "DiagnosticHint" } })
key("<CR>")
assert(not api.nvim_win_is_valid(right) and request("open").params.session == first.id)
key("<Esc>")
api.nvim_set_current_win(bottom)
key("q")

key(" cs")
request("list").reply(nil, {})
contains(lines()[1], "Active なセッションはありません。:AgentChatNew で開始できます")
key("q")
assert(#api.nvim_list_wins() == 1)
local state_home = vim.fn.tempname()
local previous_state_home = vim.env.XDG_STATE_HOME
vim.env.XDG_STATE_HOME = state_home
local ui = require("agent_chat")
local function live(item)
  return vim.tbl_extend("force", item, { messages = {} })
end
local function header_text()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].filetype == "chat_preview_header" then return api.nvim_buf_get_lines(buf, 0, 1, false)[1] end
  end
end
local title_input
vim.ui.input = function(opts, done) title_input = { opts = opts, done = done } end
vim.ui.select = function(actions, opts, done)
  for _, action in ipairs(actions) do
    if opts.format_item(action) == "セッションタイトルを変更" then return done(action) end
  end
  error("Missing rename action")
end
ui.open(live(second))
key("gO")
assert(title_input.opts.default == second.title)
assert(title_input.done("  検証用チャット  ") == nil)
contains(header_text(), "Pi / 検証用チャット")
assert(ui.live_session().title == second.title, "rename must not change the backend title")
key("<Esc>")
key(" cs")
request("list").reply(nil, { second })
assert(lines()[2] == "検証用チャット", lines()[2])
key("q")
ui.open(live(vim.tbl_extend("force", second, { id = "same-pi-session-reopened" })))
contains(header_text(), "Pi / 検証用チャット")
vim.cmd.runtime("plugin/agent_chat.lua")
vim.cmd.AgentChatRename()
assert(title_input.opts.default == "検証用チャット")
title_input.done(nil)
contains(header_text(), "Pi / 検証用チャット")
vim.cmd.AgentChatRename()
title_input.done("")
contains(header_text(), second.title)
assert(ui.session_title(second) == second.title)
key("<Esc>")
vim.env.XDG_STATE_HOME = previous_state_home
vim.fn.delete(state_home, "rf")
ui.open(live(second))
local decision, expected_title, confirmations = 1, second.title, 0
vim.ui.select = function(options, opts, done)
  confirmations = confirmations + 1
  contains(opts.prompt, expected_title)
  assert(options[1] == "キャンセル")
  contains(options[2], "終了する")
  done(options[decision])
end
key(" cs")
local active_window = api.nvim_get_current_win()
local active_list = request("list")
key("d")
assert(request("list") == active_list, "loading rows cannot be closed")
active_list.reply(nil, { second, first }) -- older item listed first; picker must sort newest first
assert(lines()[2] == first.title and lines()[4] == second.title, "active list must sort by newest lastPromptAt")
key("jd")
assert(request("list") == active_list and ui.live_session().id == second.id)
local request_count = #requests
decision = 2
assert(vim.fn.maparg("D", "n", false, true).buffer == 1, "D should be available in the active list")
key("D")
local close = request("close")
assert(close.params.session == second.id)
key("d")
assert(#requests == request_count + 1)
close.reply()
request("list").reply(nil, { first })
assert(api.nvim_get_current_win() == active_window and ui.live_session() == nil)
assert(#lines() == 2)
assert(lines()[2] == first.title, lines()[2])
key("q")

key(" cS")
local workspace_window = api.nvim_get_current_win()
request("list").reply(nil, { first })
local saved = request("pi_sessions")
saved.reply(nil, { history })
local confirmed = confirmations
key("jD")
assert(confirmations == confirmed and request("pi_sessions") == saved, "D never closes saved history")
expected_title = first.title
key("kd")
assert(request("close").params.session == first.id)
request("close").reply()
request("list").reply(nil, {})
request("pi_sessions").reply(nil, { history })
assert(api.nvim_get_current_win() == workspace_window and #lines() == 1)
contains(lines()[1], history.title)
key("q")

-- AgentChatRestart: lists live sessions, shuts down broker, re-imports Pi sessions,
-- preserves custom titles, and reopens the previously active chat.
do
  local restart_state = vim.fn.tempname()
  local prev_state = vim.env.XDG_STATE_HOME
  vim.env.XDG_STATE_HOME = restart_state
  local titles = require("agent_chat.integrations.session_titles")
  local alpha = { id = "live-a", backend = "pi", cwd = dir, title = "Alpha", piSessionId = "pi-alpha", messages = {} }
  local beta = { id = "live-b", backend = "pi", cwd = dir, title = "Beta", piSessionId = "pi-beta", messages = {} }
  titles.set(alpha, "カスタムAlpha")
  ui.open(alpha)

  local orig_confirm = vim.fn.confirm
  vim.fn.confirm = function() return 2 end
  vim.cmd.AgentChatRestart()

  request("list").reply(nil, { alpha, beta, { id = "oc-1", backend = "opencode", cwd = dir, title = "OC" } })
  vim.fn.confirm = orig_confirm
  assert(ui.live_session() == nil, "restart hides live chat before shutting down")
  request("shutdown").reply()
  assert(vim.wait(1000, function() return requests[#requests].method == "pi_import" end), "first pi_import queued")
  local imp1 = request("pi_import")
  assert(imp1.params.source == "pi-alpha" and imp1.params.cwd == dir)
  imp1.reply(nil, { id = "new-a", backend = "pi", cwd = dir, title = "Alpha", piSessionId = "pi-alpha-copy", messages = {} })
  local imp2 = request("pi_import")
  assert(imp2.params.source == "pi-beta")
  imp2.reply(nil, { id = "new-b", backend = "pi", cwd = dir, title = "Beta", piSessionId = "pi-beta-copy", messages = {} })

  local reopen = request("open")
  assert(reopen.params.session == "new-a", "previously active session should reopen automatically")
  local reopened_snap = { id = "new-a", backend = "pi", cwd = dir, title = "Alpha", piSessionId = "pi-alpha-copy", messages = {} }
  reopen.reply(nil, reopened_snap)
  assert(ui.live_session() and ui.live_session().id == "new-a")
  assert(titles.get(reopened_snap) == "カスタムAlpha", "custom title should carry over to restored copy")
  ui.hide_live()
  vim.env.XDG_STATE_HOME = prev_state
  vim.fn.delete(restart_state, "rf")
end

print("AgentChat sessions: layouts, refresh, cursor-row close in both lists, restart restore, history and display title changes passed")
