-- nvim --headless -u NONE -i NONE -l test/agent_chat_tools.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api = vim.api
local tools = require("agent_chat.ui.tools")
local context = require("agent_chat.integrations.buffer_context")
vim.o.columns = 92
vim.o.lines = 32
vim.env.PI_USD_JPY_RATE = "160"

local snapshot = {
  usage = { model = "provider/main-model", used = 345, size = 8192, cost = { amount = 0.003, currency = "USD" } },
  messages = {
    { role = "assistant", time = "12:01", tools = { {
      id = "child-1", title = "subagent", status = "in_progress", subagents = {
        { agent = "scout", model = "provider/child-model", task = "Find the heading\nwithout any edits", status = "running",
          progress = "README.md を読んでいます", cost = { amount = 0, currency = "USD" },
          usage = { input = 1000, output = 100, cacheRead = 30, cacheWrite = 4 } },
        { agent = "reviewer", status = "pending", task = "Check the title" },
      },
    } } },
  },
}
local function key(k) api.nvim_feedkeys(vim.keycode(k), "mx", false) end
local function content()
  return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end
local function contains(text, fragment)
  assert(text:find(fragment, 1, true), fragment .. " not found in\n" .. text)
end

local editor = api.nvim_get_current_win()
local unconfigured = tools.open(snapshot)
assert(#api.nvim_buf_get_keymap(unconfigured.buf, "n") == 0, "AgentChat tools must not install default mappings")
api.nvim_win_close(unconfigured.win, false)

test.setup_buffer_keymaps()
local panel = tools.open(snapshot)
assert(api.nvim_win_get_config(panel.win).relative == "" and #api.nvim_list_wins() == 2)
assert(not vim.bo.modifiable and vim.bo.filetype == "agent_chat_tools")
contains(content(), "provider/main-model")
contains(content(), "$0.003000 · 約0.48円")
contains(content(), "345/8192")
contains(content(), "> SubAgent (2 件)")
assert(not content():find("Find the heading", 1, true))
key("<CR>")
contains(content(), "> SubAgent - provider/child-model · $0.000000 · 約0.00円 · 1,134 tokens")
contains(content(), "> SubAgent - 未報告 · 料金待ち · tokens 待ち")
assert(not content():find("Find the heading", 1, true))
for i, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
  if line:find("> SubAgent - provider/child-model", 1, true) then
    api.nvim_win_set_cursor(0, { i, 0 })
    break
  end
end
key("<CR>")
contains(content(), "Find the heading\n        without any edits")
assert(not content():find("Check the title", 1, true))
contains(content(), "README.md を読んでいます")
snapshot.messages[1].tools[1].subagents[1].status = "completed"
snapshot.messages[1].tools[1].subagents[1].output = "Heading: CHAT TEST"
panel.update(snapshot)
contains(content(), "scout  [completed]")
contains(content(), "Heading: CHAT TEST")
key("<CR>")
assert(not content():find("Heading: CHAT TEST", 1, true))
key("<Esc>")
assert(not api.nvim_win_is_valid(panel.win) and api.nvim_get_current_win() == editor)
assert(tools.cost({ amount = 0, currency = "EUR" }) == "EUR 0.000000")
assert(tools.cost({ currency = "USD" }) == "未報告")
local usd = function(amount) return { amount = amount, currency = "USD" } end
local fields = tools.header_fields({
  usage = { model = "github-copilot/gpt-6.2-sol", cost = usd(1000.12), used = 6000, size = 10000 },
  costBreakdown = { main = 997.37, sub = 2.75, currency = "USD" },
})
assert(vim.deep_equal(fields, { "github-copilot/gpt-6.2-sol", "all: $1000.12(約160019.20円)", "main: $997.37",
  "sub: $2.75", "tokens: 6k/10k(60%)" }), vim.inspect(fields))
local ledger = { main = 1, sub = 0, currency = "USD" }
local ledger_only = tools.header_fields({ costBreakdown = ledger })
assert(ledger_only[2]:find("all: $1.00", 1, true) and ledger_only[4] == "sub: $0.00")
local mismatched = tools.header_fields({ usage = { cost = usd(2) }, costBreakdown = ledger })
assert(mismatched[2]:find("all: $2.00", 1, true) and mismatched[3] == "main: 未報告" and mismatched[4] == "sub: 未報告")
assert(tools.context_badge({ used = 110000, size = 1100000 }) == "(10%/1.1M)")
assert(tools.context_badge({ size = 128000 }) == "(?/128k)")
assert(tools.context_badge({ used = 12000 }) == "(12k/?)")
assert(tools.context_badge({ used = 0, size = 128000 }) == "(0%/128k)")
assert(tools.context_badge(nil) == "")
assert(tools.context_usage({ used = -10, size = 10000 }, true) == "未報告/10k")
assert(tools.context_usage({ used = 10001, size = 10000 }) == "10001/10000(100%)")
local edits = tools.fold_rows({
  { kind = "edit", target = "hoge.lua", status = "completed" },
  { title = "write_file", target = "src/new.lua", status = "completed" },
  { kind = "edit", status = "completed" },
})
assert(edits[1].text == "> Edit - hoge.lua")
assert(edits[2].text == "> Edit - src/new.lua")
assert(edits[3].text == "> Edit")
local shells = tools.fold_rows({
  { title = "powershell", kind = "other", status = "completed", command = "Get-Location\r\nGet-Date" },
  { title = "bash", kind = "execute", status = "completed", command = "pwd" },
  { title = "pwsh", status = "completed" },
})
assert(shells[1].text == "> PowerShell - Get-Location Get-Date")
assert(shells[2].text == "> Execute - pwd")
assert(shells[3].text == "> PowerShell")

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/workspace", "p")
local buf = api.nvim_create_buf(true, false)
api.nvim_buf_set_name(buf, tmp .. "/workspace/file.lua")
api.nvim_buf_set_lines(buf, 0, -1, false, { "return 'unsaved'" })
vim.bo[buf].filetype = "lua"
local attachment = assert(context.buffer_attachment(buf, tmp .. "/workspace", false))
assert(attachment.label == "File: file.lua")
contains(attachment.text, "return 'unsaved'")
local other = api.nvim_create_buf(true, false)
api.nvim_buf_set_name(other, tmp .. "/workspace-else/file.lua")
assert(not context.buffer_attachment(other, tmp .. "/workspace", false))
vim.diagnostic.set(api.nvim_create_namespace("chat_tools_test"), buf, { { lnum = 0, col = 4, severity = 1, message = "Test\nproblem" } })
local problem = assert(context.buffer_attachment(buf, tmp .. "/workspace", true))
assert(problem.label == "Diagnostics: file.lua")
contains(problem.text, "1:5 [ERROR] Test problem")
vim.fn.delete(tmp, "rf")
print("AgentChat tools: live child history, model/cost formatting, unsaved file and Problems attachments passed")
