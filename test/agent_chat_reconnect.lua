-- nvim --headless -u NONE -i NONE -l test/agent_chat_reconnect.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api = vim.api
vim.o.columns = 92
vim.o.lines = 32

local snapshot = {
  id = "same-session", backend = "pi", cwd = vim.fn.getcwd(), busy = false, messages = {}, permissions = {},
}
for i = 1, 24 do
  snapshot.messages[i] = { role = i % 2 == 1 and "user" or "assistant", time = "12:00", text = "old message " .. i }
end
local requests, receiver, answer = {}, nil, "recovered"
package.loaded["agent_chat.integrations.broker_client"] = {
  subscribe = function(callback)
    receiver = callback
    return function() receiver = nil end
  end,
  request = function(method, params, callback, opts)
    requests[#requests + 1] = { method = method, params = params, opts = opts }
    assert(method == "open", "reconnect must not send or cancel any prompt")
    assert(params.session == snapshot.id and opts.existing_only, "reconnect must not create another session")
    if not answer then return callback("existing broker is not running") end
    local copy = vim.deepcopy(snapshot)
    copy.messages[#copy.messages + 1] = { role = "assistant", time = "12:01", text = answer }
    callback(nil, copy)
  end,
}

local function wait_for(check, title)
  assert(vim.wait(1800, check, 10), "Timed out: " .. title)
end
local function key(input)
  api.nvim_feedkeys(vim.keycode(input), "mx", false)
end
local function content(buf)
  return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local render = require("agent_chat.ui.render")
local turn = render.turn
local rendered = 0
render.turn = function(...)
  rendered = rendered + 1
  return turn(...)
end

test.setup_buffer_keymaps()
local ui = require("agent_chat")
ui.open(vim.deepcopy(snapshot))
local composer = api.nvim_get_current_buf()
local composer_win = api.nvim_get_current_win()
api.nvim_buf_set_lines(composer, 0, -1, false, { "送信していない下書き" })
key("<Tab>")
local chat = api.nvim_get_current_buf()
local chat_win = api.nvim_get_current_win()
assert(rendered == 24)
api.nvim_win_set_cursor(chat_win, { 2, 0 })
receiver(nil, "connection closed")
wait_for(function() return content(chat):find("recovered", 1, true) end, "same session reconnect")
assert(#requests == 1 and rendered == 25, "reconnect must keep the old rendered history")
assert(api.nvim_win_get_cursor(chat_win)[1] == 2, "reconnect must not jump away from older messages")
assert(api.nvim_buf_get_lines(composer, 0, -1, false)[1] == "送信していない下書き")

local original = ui.live_session()
for i = 1, 30 do
  local update = vim.deepcopy(original)
  update.messages[#update.messages].text = "chunk " .. i
  update.busy = true
  receiver(update)
end
wait_for(function() return content(chat):find("chunk 30", 1, true) end, "burst snapshots")
assert(rendered == 26, "a burst should render only the last change")
assert(api.nvim_win_get_cursor(chat_win)[1] == 2)

answer = nil
receiver(nil, "connection closed") -- Immediately after a successful reconnect: no auto retry loop.
assert(not vim.wait(300, function() return #requests > 1 end), "unexpected retry during cooldown")
api.nvim_set_current_win(composer_win)
key("<CR>")
assert(#requests == 1 and api.nvim_get_current_line() == "送信していない下書き")
api.nvim_set_current_win(chat_win)
api.nvim_win_set_cursor(chat_win, { api.nvim_buf_line_count(chat), 0 })
key("<CR>")
assert(#requests == 2 and content(chat):find("existing broker is not running", 1, true))
answer = "manually reattached"
key("<CR>")
wait_for(function() return content(chat):find("manually reattached", 1, true) end, "manual reconnect")
assert(#requests == 3 and api.nvim_buf_get_lines(composer, 0, -1, false)[1] == "送信していない下書き")
key("<Esc>")
assert(receiver == nil)

ui.open(vim.deepcopy(snapshot)) -- A fresh panel can schedule an automatic attempt.
key("<Tab>")
answer = nil
receiver(nil, "connection closed")
key("G<CR>") -- The manual attempt supersedes the already scheduled one, even if it fails.
assert(#requests == 4 and content(api.nvim_get_current_buf()):find("existing broker is not running", 1, true))
assert(not vim.wait(300, function() return #requests > 4 end), "queued auto retry survived a manual attempt")
key("<Esc>")
assert(receiver == nil)
print("AgentChat UI: cached history, coalesced updates, same-session reconnect, no prompt replay, draft preservation passed")
