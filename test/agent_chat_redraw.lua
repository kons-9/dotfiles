-- nvim --headless -u NONE -i NONE -l test/agent_chat_redraw.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api = vim.api
vim.o.columns = 92
vim.o.lines = 32

local receiver
package.loaded["agent_chat.integrations.broker_client"] = {
  subscribe = function(callback) receiver = callback; return function() receiver = nil end end,
}
local function snapshot(text, streaming)
  return {
    id = "redraw-test", backend = "opencode", cwd = vim.fn.getcwd(), busy = streaming,
    messages = { { role = "assistant", time = "12:00", text = text, streaming = streaming } },
    permissions = {}, lastTurn = not streaming and { index = 1 } or nil,
  }
end

test.setup_buffer_keymaps()
local ui = require("agent_chat")
local completed = 0
api.nvim_create_autocmd("User", {
  pattern = "AgentChatTurnDone", callback = function() completed = completed + 1 end,
})
ui.open(snapshot("initial chunk", true))
local composer = api.nvim_get_current_buf()
local chat = assert(vim.iter(api.nvim_list_wins()):map(api.nvim_win_get_buf):find(function(buf)
  return vim.bo[buf].filetype == "chat_preview_transcript"
end))
local function transcript()
  return table.concat(api.nvim_buf_get_lines(chat, 0, -1, false), "\n")
end

local timers, defer = {}, vim.defer_fn
vim.defer_fn = function(fn, delay) timers[#timers + 1] = { fn = fn, delay = delay } end
_G.agent_chat_redraw_test = function()
  assert(api.nvim_get_mode().mode == "i" and api.nvim_get_current_buf() == composer)
  receiver(snapshot("first chunk", true))
  receiver(snapshot("last chunk", true))
  assert(#timers == 1 and timers[1].delay == 150 and transcript():find("initial chunk", 1, true))
  timers[1].fn()
  assert(transcript():find("last chunk", 1, true) and not transcript():find("first chunk", 1, true))
  receiver(snapshot("almost done", true))
  receiver(snapshot("final response", false))
  assert(#timers == 3 and timers[2].delay == 150 and timers[3].delay == 50)
  timers[3].fn()
  timers[2].fn()
  assert(transcript():find("final response", 1, true) and completed == 1)
end
api.nvim_feedkeys(vim.keycode("idraft<Cmd>lua agent_chat_redraw_test()<CR> text<Esc>"), "nx", false)
assert(completed == 1 and api.nvim_get_current_line() == "draft text")
receiver(snapshot("normal mode", true))
assert(#timers == 4 and timers[4].delay == 50)
vim.defer_fn = defer
print("AgentChat redraw: coalesced stream while typing, fast completion, unchanged draft passed")
