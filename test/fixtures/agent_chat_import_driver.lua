-- Driven by the real Pi import test in chat_bridge_broker.test.mjs.
local api = vim.api
local test = dofile(vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(arg[0])), "agent_chat_test.lua"))
local origin = assert(vim.env.CHAT_BRIDGE_IMPORT_SOURCE)
local marker = assert(vim.env.CHAT_BRIDGE_IMPORT_MARKER)
local follow_up = assert(vim.env.CHAT_BRIDGE_IMPORT_PROMPT)
local reply = assert(vim.env.CHAT_BRIDGE_IMPORT_REPLY)
local model = assert(vim.env.CHAT_BRIDGE_IMPORT_EXPECT_MODEL)
local live = vim.env.CHAT_BRIDGE_IMPORT_LIVE == "1"
local function normalize_reply(text)
  return (vim.trim(text):gsub("^`([^`]+)`$", "%1"))
end
vim.o.columns = 92
vim.o.lines = 32

local function wait_for(check, title)
  assert(vim.wait(22000, check, 15), "Timed out: " .. title)
end
local function key(keys)
  api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end
local function lines()
  return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end
local function contains(body, fragment)
  assert(body:find(fragment, 1, true), "Missing: " .. fragment)
end

local ui = require("agent_chat")
vim.cmd.runtime("plugin/agent_chat.lua")
test.setup_global_keymaps()
test.setup_buffer_keymaps()
vim.ui.select = function() error("Workspace history should not use vim.ui.select") end
key(" cS")
wait_for(function()
  return vim.wo.winbar:find("AgentChat セッション", 1, true) and lines():find("AgentChat archive fixture", 1, true)
end, "Workspace history appears without a live chat")
local picked
for row, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
  if line:find("AgentChat archive fixture", 1, true) then
    assert(line:find("履歴", 1, true))
    api.nvim_win_set_cursor(0, { row, 0 })
    picked = true
    break
  end
end
assert(picked, "Saved Pi chat missing from workspace history")
key("<CR>")
wait_for(function() return ui.live_session() ~= nil end, "import from workspace history")
local copied = ui.live_session()
assert(copied.importedFrom == origin and copied.piSessionId ~= origin)
assert(not copied.busy and #copied.permissions == 0)
assert(copied.piContextPaths == nil, "Read history must not be reported as automatically loaded")
if not live then
  vim.cmd.AgentChatContext()
  local context = lines()
  contains(context, "AgentChat のローカル検出）\n  - " .. vim.fs.joinpath(vim.fn.getcwd(), "AGENTS.md"))
  contains(context, "未確認（読み込み状況の報告なし")
  key("q")
end
assert(copied.messages[1].role == "user" and copied.messages[1].text:find(marker, 1, true))
key("<Tab>")
if not live then
  contains(lines(), "指示（自動検出）: AGENTS.md")
  assert(not lines():find("Context integration test fixture.", 1, true))
end
contains(lines(), "Archive marker:") -- The long marker wraps in the side pane.
local archive = lines()
contains(archive, "Saved assistant response")
contains(archive, "fixture/background")
contains(archive, "$0.002600")
contains(archive, "27 tokens")
local before = assert(archive:find("Saved assistant response", 1, true))
local first = assert(archive:find("> Read - AGENTS.md", 1, true))
local second = assert(archive:find("> Read - notes/fixture.lua", 1, true))
local middle = assert(archive:find("Saved text between tools", 1, true))
local subagent = assert(archive:find("> SubAgent", 1, true))
assert(before < first and first < second and second < middle and middle < subagent
  and subagent < archive:find("The fixture is ready.", 1, true))
assert(copied.messages[2].text == "保存済み\nSaved **assistant** response\nSaved text between tools\n",
  "Markdown rendering must not alter stored content")
assert(not archive:find("Saved first read content", 1, true))
for row, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
  if line:find("> Read - AGENTS.md", 1, true) then
    api.nvim_win_set_cursor(0, { row, 0 })
    break
  end
end
key("<CR>")
local expanded = lines()
contains(expanded, "v Read - AGENTS.md")
contains(expanded, "Saved first read content")
assert(not expanded:find("Saved second read content", 1, true))
key("<CR>")
key("gl")
assert(vim.bo.filetype == "agent_chat_tools")
key("<CR>")
for _, fragment in ipairs({ "Inspect the fixture marker", "fixture/scout", "$0.004200", "Fixture inspected" }) do
  contains(lines(), fragment)
end
key("<Esc>")
key("<Tab>")
assert(vim.bo.filetype == "chat_preview_input")
-- Never send to a different model if the requested smoke-test model was unavailable.
assert(ui.live_session().usage.model == model, "Unexpected model; no prompt was sent")
api.nvim_buf_set_lines(0, 0, -1, false, { follow_up })
key("<CR>")
wait_for(function()
  local current = ui.live_session()
  return current and not current.busy and #current.messages > #copied.messages
end, "response to follow-up prompt")
local current = ui.live_session()
assert(not current.error, current.error)
local answer = current.messages[#current.messages]
assert(normalize_reply(answer.text) == reply, "Wrong follow-up response")
if live then
  assert(#(answer.tools or {}) == 0 and #current.permissions == 0, "Unexpected tool or permission")
else
  local path = assert(current.piContextPaths and current.piContextPaths[1], "No Pi context report")
  assert(vim.fs.basename(path) == "AGENTS.md")
  vim.cmd.AgentChatContext()
  local context = lines()
  assert(context:find("自動読み込み）\n  - " .. path, 1, true), context)
  assert(context:find("一致（パスのみ）", 1, true), context)
  assert(not context:find("Context integration test fixture.", 1, true), "The context panel must list paths only")
  key("q")
end
key("<Esc>")
assert(ui.live_session() == nil)
vim.cmd.AgentChat("pi")
wait_for(function() return ui.live_session() and ui.live_session().id == copied.id end, "attach to the running copy")
assert(normalize_reply(ui.live_session().messages[#current.messages].text) == reply)
print("AgentChat import through the picker, child history, follow-up, and reconnect passed: " .. current.piSessionId)
