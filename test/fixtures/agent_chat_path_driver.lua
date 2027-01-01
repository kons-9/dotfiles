-- Launched under controlled PATH profiles by chat_bridge_path.test.mjs.
local api = vim.api
local test = dofile(vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(arg[0])), "agent_chat_test.lua"))
local profile = assert(vim.env.CHAT_BRIDGE_PATH_PROFILE)
vim.o.columns = 92
vim.o.lines = 32

local function wait_for(check, title)
  assert(vim.wait(22000, check, 20), "Timed out: " .. title)
end

local notifications = {}
vim.notify = function(message) notifications[#notifications + 1] = tostring(message) end
vim.cmd.runtime("plugin/agent_chat.lua")
test.setup_global_keymaps()
test.setup_buffer_keymaps()
local ui = require("agent_chat")
local transport = require("agent_chat.integrations.broker_client")
local function notes() return table.concat(notifications, "\n") end
local function has_note(text) return notes():find(text, 1, true) ~= nil end

local ok, err = xpcall(function()
  vim.cmd.AgentChatCheck()
  wait_for(function() return #notifications > 0 end, "path diagnostic")
  assert(has_note("Node.js ") and has_note("pi-acp: ") and has_note("pi: "), notes())
  assert(not vim.uv.fs_stat(vim.fs.joinpath(vim.fn.stdpath("state"), "chat_bridge", "endpoint.json")),
    "path diagnostic must not start a broker")
  -- Check the structured output separately so a missing-tool message cannot
  -- pass by merely having the expected diagnostic labels.
  local checked, check_err, resolved
  transport.check(function(e, result)
    checked, check_err, resolved = true, e, result
  end)
  wait_for(function() return checked end, "resolved tools")
  assert(not check_err, check_err)
  assert(resolved.node and resolved.piAcp and resolved.pi, vim.inspect(resolved.errors))
  assert(vim.uv.fs_stat(resolved.node) and vim.uv.fs_stat(resolved.piAcp) and vim.uv.fs_stat(resolved.pi))

  api.nvim_feedkeys(" cc", "mx", false)
  wait_for(function() return ui.live_session() or #notifications > 1 end, "AgentChat Pi session")
  local session = assert(ui.live_session(), notes())
  assert(session.backend == "pi" and session.piSessionId, vim.inspect(session.backend))
  assert(#session.messages == 0 and not session.busy, "no model prompt should be sent")
  print("Actual Neovim -> broker -> pi-acp -> Pi: " .. profile .. " passed (no prompt)")
end, debug.traceback)

local descriptor = vim.fs.joinpath(vim.fn.stdpath("state"), "chat_bridge", "endpoint.json")
if vim.uv.fs_stat(descriptor) then
  local stopped
  transport.request("shutdown", {}, function() stopped = true end)
  vim.wait(4000, function() return stopped end, 20)
end
assert(ok, err)
