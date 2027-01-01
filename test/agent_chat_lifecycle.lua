-- nvim --headless -u NONE -i NONE -l test/agent_chat_lifecycle.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api = vim.api
vim.o.columns, vim.o.lines = 92, 32
vim.o.number = true

local subscribers, requests = {}, {}
local function receiver(...)
  for _, callback in ipairs(vim.tbl_keys(subscribers)) do
    if subscribers[callback] then callback(...) end
  end
end
package.loaded["agent_chat.integrations.broker_client"] = {
  subscribe = function(callback)
    subscribers[callback] = true
    return function() subscribers[callback] = nil end
  end,
  request = function(method, params, callback, opts)
    requests[#requests + 1] = { method = method, params = params, reply = callback, opts = opts }
  end,
}
test.setup_buffer_keymaps()
local ui = require("agent_chat")
local layout = require("agent_chat.ui.layout")
local function snapshot(id)
  return { id = id, backend = "pi", cwd = vim.fn.getcwd(), messages = {}, permissions = {}, busy = false }
end
local function key(input)
  api.nvim_feedkeys(vim.keycode(input), "mx", false)
end
local function wait_for(check, title)
  assert(vim.wait(1500, check, 10), "Timed out: " .. title)
end
local function lines(buf)
  return table.concat(api.nvim_buf_get_lines(buf or 0, 0, -1, false), "\n")
end
local function expect_attachment_status(expected)
  local win = api.nvim_get_current_win()
  assert(vim.bo.filetype == "chat_preview_input")
  local bar = api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
  assert(bar:find(expected, 1, true), bar)
end
local function last_request(method)
  local entry = requests[#requests]
  assert(entry and entry.method == method, "Expected a " .. method .. " request")
  return entry
end

-- Acknowledgment and progress may arrive in either order. An ACK alone must
-- not unlock the composer or hide Ctrl+C before the snapshot reaches the view.
local initial = snapshot("fast-ack")
local finished = 0
api.nvim_create_autocmd("User", {
  pattern = "AgentChatTurnDone",
  callback = function(ev)
    if ev.data.session == initial.id then finished = finished + 1 end
  end,
})
ui.open(initial)
local composer = api.nvim_get_current_buf()
api.nvim_set_current_line("first prompt")
key("<CR>")
local submission = last_request("send")
assert(submission.params.attachmentLabels == nil, "metadata is optional for a prompt without attachments")
submission.reply()
key("<Tab>")
assert(lines():find("返答を作成中", 1, true) and lines():find("q で停止", 1, true))
local transcript = api.nvim_get_current_win()
key("q")
assert(api.nvim_get_current_win() == transcript, "q must stop without closing the chat")
last_request("cancel").reply()
key("<Tab>")
api.nvim_set_current_line("next draft")
key("<CR>")
assert(#requests == 2 and lines(composer) == "next draft")
local completed = vim.deepcopy(initial)
completed.messages = {
  { role = "user", time = "12:01", text = submission.params.text },
  { role = "assistant", time = "12:01", text = "short reply" },
}
receiver(completed) -- A coalesced turn can end without a busy frame.
wait_for(function() return finished == 1 end, "coalesced turn completion")
assert(lines(composer) == "next draft")
key("<CR>")
last_request("send").reply("unused test rejection")
assert(ui.hide_live())

-- Reopen before a late rejection: restore the rejected text and attachments
-- into the new composer without overwriting a newer unsent draft.
local reopen = snapshot("late-rejection")
ui.open(reopen)
expect_attachment_status("添付なし")
api.nvim_set_current_line("keep this rejected prompt")
ui.attach({ label = "old attachment", text = "old attached text" })
ui.attach({ label = "old\nmultiline label", text = "second attachment body" })
expect_attachment_status("添付2件")
key("<CR>")
expect_attachment_status("添付なし")
local rejected = last_request("send")
assert(rejected.params.text == "keep this rejected prompt\n\nold attachment\nold attached text\n\nold multiline label\nsecond attachment body")
assert(vim.deep_equal(rejected.params.attachmentLabels, { "old attachment", "old\nmultiline label" }))
assert(lines() == "")
assert(ui.hide_live())
ui.open(vim.deepcopy(reopen))
api.nvim_set_current_line("new draft written after reopening")
ui.attach({ label = "new attachment", text = "new attached text" })
local submitted_count = #requests
key("<CR>")
assert(#requests == submitted_count, "reopening must not unlock an outstanding send")
rejected.reply("Chat broker: connection closed")
assert(lines() == "keep this rejected prompt\n\nnew draft written after reopening")
expect_attachment_status("添付3件")
key("<Tab>")
local restored = api.nvim_buf_get_lines(0, 0, -1, false)
local remove_row
for index, line in ipairs(restored) do
  if line:find("添付: old multiline label", 1, true) then remove_row = index end
end
api.nvim_win_set_cursor(0, { assert(remove_row), 0 })
key("<CR>")
assert(lines():find("添付: old attachment", 1, true))
assert(lines():find("添付: new attachment", 1, true))
assert(not lines():find("添付: old multiline label", 1, true))
assert(#requests == submitted_count, "removing a draft attachment must not contact the broker")
key("<Tab>")
expect_attachment_status("添付2件")
key("<CR>")
assert(vim.deep_equal(last_request("send").params.attachmentLabels, { "old attachment", "new attachment" }))
assert(not last_request("send").params.text:find("second attachment body", 1, true))
last_request("send").reply("unused test rejection")
assert(ui.hide_live())

-- A broker-confirmed busy frame routes to enqueue even before the redraw.
-- An enqueue rejection must not release or replace the outstanding send ticket.
local queue_session = snapshot("queue-race")
local queue_finished = 0
api.nvim_create_autocmd("User", {
  pattern = "AgentChatTurnDone",
  callback = function(ev)
    if ev.data.session == queue_session.id then queue_finished = queue_finished + 1 end
  end,
})
ui.open(queue_session)
api.nvim_set_current_line("initial send")
key("<CR>")
local queue_initial = last_request("send")
local running = vim.deepcopy(queue_session)
running.busy = true
running.messages = {
  { role = "user", time = "12:01", text = queue_initial.params.text },
  { role = "assistant", time = "12:01", text = "", streaming = true },
}
receiver(running)
assert(not ui.live_session().busy, "the mock busy frame has not been drawn yet")
api.nvim_set_current_line("queued draft")
ui.attach({ label = "queued attachment", text = "attached text" })
key("<CR>")
local queue_rejected = last_request("enqueue")
assert(queue_rejected.params.session == queue_session.id and queue_rejected.params.text == "queued draft\n\nqueued attachment\nattached text")
assert(vim.deep_equal(queue_rejected.params.attachmentLabels, { "queued attachment" }))
assert(lines() == "")
api.nvim_set_current_line("new draft")
queue_rejected.reply("Queue is full")
assert(lines() == "queued draft\n\nnew draft")
key("<Tab>")
assert(lines():find("queued attachment", 1, true))
key("<Tab>")
key("<CR>")
last_request("enqueue").reply("Chat broker: connection closed")
local queue_count = #requests
assert(lines() == "queued draft\n\nnew draft")
assert(not vim.wait(120, function() return #requests ~= queue_count end), "uncertain enqueue was replayed")

-- Multiple lastTurn updates can reach the frontend before a single redraw or
-- while the next prompt is already running. Idle with the same index is not a completion.
for _, index in ipairs({ 2, 4, 4 }) do
  local next_turn = vim.deepcopy(running)
  next_turn.lastTurn = { index = index, outcome = "done" }
  receiver(next_turn)
end
wait_for(function() return queue_finished == 2 end, "lastTurn changes while busy")
assert(ui.live_session().busy)
local idle = vim.deepcopy(ui.live_session())
idle.busy = false
receiver(idle)
wait_for(function() return not ui.live_session().busy end, "idle frame after reported completions")
assert(queue_finished == 2)
key("<CR>")
assert(#requests == queue_count and lines() == "queued draft\n\nnew draft", "outstanding send must still hold the draft")
queue_initial.reply()
key("<CR>")
assert(#requests == queue_count + 1 and last_request("send").params.session == queue_session.id)
last_request("send").reply("unused test rejection")
assert(ui.hide_live())

-- The previous turn can finish before the broker has processed an enqueue.
-- Both Enter and Ctrl+C must still target the queue/session on that idle frame.
local revision_session = vim.tbl_extend("force", snapshot("queue-revision"), { busy = true, queueRevision = 0 })
local function queue_frame(revision, fields)
  return vim.tbl_extend("force", revision_session, { busy = false, queueRevision = revision }, fields or {})
end
local function enter(text, method)
  local count = #requests
  api.nvim_set_current_line(text)
  key("<CR>")
  assert(#requests == count + 1, "Expected one new " .. method .. " request")
  return last_request(method)
end
ui.open(revision_session)
local first_enqueue = enter("first queued prompt", "enqueue")
receiver(queue_frame(0))
wait_for(function() return not ui.live_session().busy end, "preceding idle frame")
key("<C-c>")
assert(last_request("cancel").params.session == revision_session.id)
last_request("cancel").reply()
local second_enqueue = enter("second queued prompt", "enqueue")
second_enqueue.reply(nil, { id = "second", revision = 2 })
first_enqueue.reply(nil, { id = "first", revision = 1 })
receiver(queue_frame(1)) -- Not enough for the second ACK, even after the first settles.
key("<C-c>")
last_request("cancel").reply()
local third_enqueue = enter("third queued prompt", "enqueue")
receiver(queue_frame(4)) -- A coalesced frame can overtake an ACK's revision.
local count = #requests
key("<C-c>")
assert(#requests == count + 1, "A matching snapshot alone must not release an enqueue")
last_request("cancel").reply()
third_enqueue.reply(nil, { id = "third", revision = 3 })
count = #requests
key("<C-c>")
assert(#requests == count, "A late ACK should reconcile before the pending redraw")
enter("new send after both signals", "send").reply("unused test rejection")
assert(ui.hide_live() and not next(subscribers))

-- Keep tickets isolated across a session switch, and observe a frame for the
-- old session even with no composer visible.
revision_session = vim.tbl_extend("force", snapshot("switched-queue"), { busy = true, queueRevision = 0 })
ui.open(revision_session)
local switched = enter("enqueue before switching", "enqueue")
local other_session = vim.tbl_extend("force", snapshot("other-queue"), { queueRevision = 99 })
ui.open(other_session)
receiver(other_session)
enter("unrelated idle session", "send").reply("unused test rejection")
switched.reply(nil, { id = "switched", revision = 1 })
assert(ui.hide_live() and next(subscribers), "Another session's revision must not settle this ACK")
receiver(queue_frame(1))
assert(not next(subscribers), "A hidden session's snapshot and ACK must settle its ticket")
ui.open(queue_frame(1))
enter("new send after re-open", "send").reply("unused test rejection")
assert(ui.hide_live())

revision_session = vim.tbl_extend("force", snapshot("reconnecting-queue"), { busy = true, queueRevision = 0 })
ui.open(revision_session)
enter("enqueue before disconnect", "enqueue").reply(nil, { id = "reconnected", revision = 1 })
receiver(nil, "connection closed")
count = #requests
api.nvim_set_current_line("draft through reconnect")
key("<CR>")
assert(#requests == count and lines() == "draft through reconnect")
key("<Tab>G<CR>")
local reconnect = last_request("open")
assert(reconnect.opts.existing_only and reconnect.params.session == revision_session.id)
receiver(queue_frame(0, { busy = true })) -- An old pending frame must not overwrite the open reply.
reconnect.reply(nil, queue_frame(1))
key("<Tab><CR>")
assert(#requests == count + 2 and last_request("send").params.text == "draft through reconnect")
last_request("send").reply("unused test rejection")
assert(ui.hide_live() and not next(subscribers))

-- Legacy success ACKs have an id but no revision. Treat them as accepted
-- without leaving the UI enqueuing indefinitely or restoring a sent draft.
local legacy = vim.tbl_extend("force", snapshot("legacy-queue"), { busy = true })
ui.open(legacy)
local legacy_ack = enter("legacy enqueue", "enqueue")
receiver(vim.tbl_extend("force", legacy, { busy = false }))
legacy_ack.reply(nil, { id = "legacy" })
assert(lines() == "")
enter("new send on legacy broker", "send").reply("unused test rejection")
assert(ui.hide_live() and not next(subscribers))

-- A failed attempt to lay out the chat is not a new empty draft.
local no_room = snapshot("no-room")
ui.open(no_room)
api.nvim_set_current_line("draft before failing to split")
ui.attach({ label = "saved attachment", text = "saved context" })
assert(ui.hide_live())
local open_input = layout.input
layout.input = function() error("simulated insufficient room for composer") end
ui.open(vim.deepcopy(no_room))
layout.input = open_input
assert(not ui.live_session() and #api.nvim_list_wins() == 1)
ui.open(vim.deepcopy(no_room))
assert(lines() == "draft before failing to split")
key("<Tab>")
assert(lines():find("saved attachment", 1, true))
assert(ui.hide_live())

-- Repurposing a pane must not steal focus or keep chat UI options on files.
ui.open(snapshot("repurposed"))
local reused = api.nvim_get_current_win()
ui.attach({ label = "attachment-only draft", text = "do not discard" })
vim.cmd.enew()
api.nvim_set_current_line("new editor file, not an AgentChat draft")
vim.wo[reused].colorcolumn = "101"
wait_for(function() return not ui.live_session() end, "repurposed composer cleanup")
assert(api.nvim_get_current_win() == reused and api.nvim_win_is_valid(reused))
assert(lines() == "new editor file, not an AgentChat draft")
assert(vim.wo[reused].winbar == "" and vim.wo[reused].winhighlight == "" and not vim.wo[reused].winfixheight)
assert(vim.wo[reused].number and vim.wo[reused].colorcolumn == "101", "must preserve the new buffer's settings")
vim.cmd.only()
ui.open(snapshot("repurposed"))
assert(lines() == "")
key("<Tab>")
assert(lines():find("attachment-only draft", 1, true))
assert(ui.hide_live())

-- BufWinLeave alone misses a buffer still shown in another :split.
ui.open(snapshot("duplicated"))
local input_win = api.nvim_get_current_win()
key("<Tab>")
local original_chat = api.nvim_get_current_win()
local chat_buf = api.nvim_get_current_buf()
vim.cmd.split()
local duplicate = api.nvim_get_current_win()
assert(duplicate ~= original_chat and api.nvim_win_get_buf(duplicate) == chat_buf)
api.nvim_set_current_win(original_chat)
vim.cmd.enew()
wait_for(function() return not ui.live_session() end, "duplicated transcript cleanup")
assert(api.nvim_get_current_win() == original_chat and not api.nvim_win_is_valid(input_win))
assert(not api.nvim_win_is_valid(duplicate) and not api.nvim_buf_is_valid(chat_buf))
assert(vim.wo[original_chat].winbar == "" and vim.wo[original_chat].winhighlight == "")
print("AgentChat lifecycle: send/stop ordering, queue revisions and recovery, failed split and pane ownership passed")
