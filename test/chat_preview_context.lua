-- nvim --headless -u NONE -i NONE -l test/chat_preview_context.lua
dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local context = require("agent_chat.integrations.buffer_context")
local api = vim.api

local function equal(actual, expected)
  assert(vim.deep_equal(actual, expected), ("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

local buf = api.nvim_get_current_buf()
api.nvim_buf_set_name(buf, "chat-preview-context-example.lua")
api.nvim_buf_set_lines(buf, 0, -1, false, { "a日本z", "b語文x", "`````", "", "ab", "abcdef" })
vim.bo[buf].filetype = "lua"
local other = api.nvim_create_buf(false, true)
local captured
vim.keymap.set("x", "<F7>", function()
  local attachment, err = context.selection(buf)
  local wrong_buf, wrong_buf_err = context.selection(other)
  captured = { attachment, err, wrong_buf, wrong_buf_err }
end)
local function visual(row, col, keys)
  captured = nil
  api.nvim_win_set_cursor(0, { row, col })
  api.nvim_feedkeys(vim.keycode(keys .. "<F7><Esc>"), "mx", false)
  assert(captured, "Visual mapping did not run")
  assert(captured[3] == nil and captured[4]:find("current buffer", 1, true))
  return assert(captured[1], captured[2])
end

equal(visual(1, 1, "vl"), {
  label = "Selection: chat-preview-context-example.lua:1",
  text = "```lua\n日本\n```",
})
equal(visual(1, 4, "vh").text, "```lua\n日本\n```")
vim.o.selection = "exclusive"
equal(visual(1, 1, "vl").text, "```lua\n日\n```")
vim.o.selection = "inclusive"
equal(visual(1, 1, "<C-v>jl").text, "```lua\n日本\n語文\n```")
equal(visual(2, 0, "<C-v>k").text, "```lua\na\nb\n```")
equal(visual(6, 1, "<C-v>k$").text, "```lua\nb\nbcdef\n```")
vim.wo.virtualedit = "block"
equal(visual(6, 1, "<C-v>k$").text, "```lua\nb     \nbcdef \n```")
vim.wo.virtualedit = ""
equal(visual(3, 0, "Vj").text, "``````lua\n`````\n\n``````")
assert(vim.bo[buf].modified, "the capture should use unsaved buffer text")
local stale, stale_err = context.selection(0)
assert(stale == nil and stale_err:find("Visual mode", 1, true), "must not read stale Visual marks")

local requested_legacy
package.preload["codecompanion.config"] = function()
  requested_legacy = true
  error("The context module must not load CodeCompanion")
end
api.nvim_win_set_cursor(0, { 1, 0 })
equal(context.current_line(), {
  label = "Line: chat-preview-context-example.lua:1",
  text = "```lua\na日本z\n```",
})
assert(context.can_share_code())
assert(context.buffer_attachment(buf, vim.fn.getcwd(), false))

local old_dir = vim.env.CHAT_PREVIEW_CONTEXT_DIR
vim.env.CHAT_PREVIEW_CONTEXT_DIR = "in-scope"
local root = vim.fn.tempname()
local literal_path = "$CHAT_PREVIEW_CONTEXT_DIR/source.lua"
local literal_buf = api.nvim_create_buf(false, false)
api.nvim_buf_set_name(literal_buf, vim.fs.joinpath(root, literal_path))
equal(context.buffer_path(literal_buf, root), literal_path)
equal(context.buffer_path(literal_buf, vim.fs.joinpath(root, "in-scope")), nil)
vim.env.CHAT_PREVIEW_CONTEXT_DIR = old_dir

local large_buf = api.nvim_create_buf(false, false)
api.nvim_buf_set_name(large_buf, vim.fs.joinpath(vim.fn.getcwd(), "large-file.lua"))
api.nvim_buf_set_lines(large_buf, 0, -1, false, { ("x"):rep(65600) })
local too_big, too_big_err = context.buffer_attachment(large_buf, vim.fn.getcwd(), false)
assert(not too_big and too_big_err and too_big_err:find("Visual 選択して添付してください", 1, true))
assert(not too_big_err:find("Visual ga", 1, true))

vim.g.agent_chat_send_code = false
assert(not context.can_share_code())
local blocked, why = context.buffer_attachment(buf, vim.fn.getcwd(), false)
assert(not blocked and why:find("コード共有", 1, true))
assert(not requested_legacy)
print("ChatPreview context: live Visual selections, current line, literal paths, and native attachment policy passed")
