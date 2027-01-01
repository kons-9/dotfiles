-- nvim --headless -u NONE -i NONE -l test/agent_chat_notify.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local tmp = vim.fn.tempname()
local project = vim.fs.joinpath(tmp, "notify-project")
vim.env.XDG_STATE_HOME = vim.fs.joinpath(tmp, "state")
vim.env.CHAT_BRIDGE_OPENCODE_ARGV = vim.json.encode({
  vim.fn.exepath("node"), vim.fs.joinpath(test.root, "test", "chat_bridge_fake_acp.mjs"), "opencode",
})
vim.fn.mkdir(project, "p")

local transport = require("agent_chat.integrations.broker_client")
local notices = {}
package.loaded.wezterm_notify = { show = function(message, title)
  notices[#notices + 1] = { message = message, title = title }
end }
require("lazydir.plugins.agent_chat")[1].config()

local function request(method, params)
  local called, err, result
  transport.request(method, params, function(e, value) called, err, result = true, e, value end)
  assert(vim.wait(20000, function() return called end), method .. " timed out")
  assert(not err, err)
  return result
end

local ok, failure = xpcall(function()
  local session = request("open", { cwd = project, backend = "opencode" }).id
  local function send(index, text, attachment_offset, expected)
    request("send", { session = session, text = text,
      attachmentOffsets = attachment_offset and { attachment_offset } or nil })
    assert(vim.wait(10000, function() return #notices >= index end), "Completion notification did not arrive")
    assert(#notices == index and notices[index].message == expected, vim.inspect(notices))
    assert(notices[index].title == "AgentChat / OpenCode / notify-project", vim.inspect(notices))
  end
  send(1, "plain prompt", nil, "応答が完了しました: 「plain prompt」")
  local prompt = "queue echo 別の依頼"
  send(2, prompt .. "\n\nFile: sample.txt\nprivate contents", #prompt,
    "応答が完了しました: 「queue echo 別の依頼」")
  -- An attachment-only message must not expose even the attachment label.
  send(3, "\n\nqueue echo private label\nprivate contents", 0, "応答が完了しました")
end, debug.traceback)
pcall(request, "shutdown", {})
vim.fn.delete(tmp, "rf")
assert(ok, failure)
print("AgentChat notifications passed")
