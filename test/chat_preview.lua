-- nvim --headless -u NONE -i NONE -l test/chat_preview.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api = vim.api
local turn = require("agent_chat.ui.render").turn
local function assistant(text)
  return { role = "assistant", time = "12:00", text = text }
end

local broken = assistant("```lua\nreturn 42")
local rows = turn(broken, 80, require("agent_chat.ui.tools").fold_rows({ { title = "Edit", status = "completed" } }))
assert(rows[3].hl == "ChatPreviewCode")
assert(rows[4].hl == "ChatPreviewWarning")
assert(rows[5].fold and rows[5].text:find("> Edit", 1, true))
local next_turn = turn(assistant("## 次の返答\n- 通常のリスト"), 80)
assert(next_turn[2].hl == "ChatPreviewHeading")
assert(next_turn[3].text:find("• 通常のリスト", 1, true))
local closed = turn(assistant("~~~~lua\n~~~\n~~~~\n## 正常"), 80)
assert(closed[3].hl == "ChatPreviewCode" and closed[4].hl == "ChatPreviewHeading")
local user = turn({ role = "user", time = "12:01", text = "```lua\n普通のテキスト" }, 80)
assert(user[2].hl == "ChatPreviewUser" and user[2].text:find("```lua", 1, true))

local source = require("agent_chat.integrations.blink").new()
local function complete(line, col)
  local items
  source:get_completions({ line = line, cursor = { 3, col or #line } }, function(result)
    items = result.items
  end)
  return items
end
assert(#complete("/") == 0)
assert(#complete("パス: \\skill:") == 0)
assert(#complete("\\skill:code-review 何か") == 0)
local skill = complete("  \\skill:reX 書類", #"  \\skill:re")[1]
assert(skill.label == "\\skill:code-review")
assert(skill.textEdit.newText == skill.label and skill.textEdit.range.start.character == 2)
assert(skill.textEdit.range["end"].character == #"  \\skill:reX" and skill.textEdit.range.start.line == 2)
local translate = require("agent_chat.core.commands").to_backend
local advertised = { { name = "/inspect" }, { name = "skill:review" } }
assert(translate("  \\inspect  hello\nnext", advertised) == "/inspect  hello\nnext")
assert(translate("\\skill:review", advertised) == "/skill:review")
for _, prose in ipairs({ [[\unknown]], [[\inspect\file]], [[\\inspect]], [[D:\inspect]], [[See \inspect]], "/chronicle" }) do
  assert(translate(prose, advertised) == prose, prose)
end

vim.o.columns = 92
vim.o.lines = 32
vim.cmd.runtime("plugin/agent_chat.lua")
test.setup_buffer_keymaps()
local editor = api.nvim_get_current_win()
local editor_buf = api.nvim_get_current_buf()
api.nvim_buf_set_lines(editor_buf, 0, -1, false, { "unsaved editor text" })
vim.cmd.ChatPreview()
local input_win, composer = api.nvim_get_current_win(), api.nvim_get_current_buf()
assert(vim.bo[composer].modifiable and vim.bo[composer].filetype == "chat_preview_input")
local function key(k) api.nvim_feedkeys(vim.keycode(k), "mx", false) end
key("<Tab>")
local chat_win, transcript = api.nvim_get_current_win(), api.nvim_get_current_buf()
assert(vim.bo[transcript].filetype == "chat_preview_transcript")
for _, buf in ipairs({ composer, transcript }) do
  for _, mode in ipairs({ "n", "i", "x" }) do
    local mapping = api.nvim_buf_call(buf, function() return vim.fn.maparg("<C-LeftMouse>", mode, false, true) end)
    assert(mapping.buffer == 1 and mapping.noremap == 1 and mapping.rhs == "<LeftMouse>")
  end
end
assert(api.nvim_buf_call(editor_buf, function() return vim.fn.maparg("<C-LeftMouse>", "n") end) == "")
local tree = vim.fn.winlayout()
local header_win = tree[2][2][2][1][2]
assert(vim.deep_equal(tree, {
  "row", { { "leaf", editor }, { "col", { { "leaf", header_win }, { "leaf", chat_win }, { "leaf", input_win } } } },
}), vim.inspect(tree))
local header = api.nvim_win_get_buf(header_win)
assert(vim.bo[header].filetype == "chat_preview_header" and not vim.bo[header].modifiable)
assert(api.nvim_win_get_height(header_win) == 5 and vim.wo[header_win].winfixheight)
local function check_header()
  assert(vim.wo[header_win].winbar:find("モデル 未報告", 1, true))
  local rows = api.nvim_buf_get_lines(header, 0, -1, false)
  assert(rows[1] == " Pi / ChatPreview")
  assert(vim.trim(rows[2]) == "あなた  ·  14:33")
  assert(vim.trim(rows[3] .. rows[4]):gsub("%s", "") == "その次のメッセージは普通に読める？")
  local ns = api.nvim_get_namespaces().chat_preview
  local marks = api.nvim_buf_get_extmarks(header, ns, 0, -1, { details = true })
  assert(#marks == 3 and marks[1][4].hl_group == "ChatPreviewUserTitle" and marks[2][4].hl_group == "ChatPreviewUser")
  assert(marks[1][3] > 0 and marks[1][3] == marks[2][3], "bubble should be right-aligned")
  assert(api.nvim_win_get_width(header_win) == api.nvim_win_get_width(chat_win))
  vim.cmd.redraw()
  local row, col = unpack(api.nvim_win_get_position(header_win))
  local model_col = col + api.nvim_win_get_width(header_win) - vim.fn.strdisplaywidth("モデル 未報告")
  assert(vim.fn.screenstring(row + 1, model_col) == "モ", "model should be right-aligned on the top row")
  assert(vim.fn.screenstring(row + 2, col + 2) == "P", "title should appear immediately below the model")
  assert(vim.fn.screenstring(row + 3, col + marks[1][3] + 2) == "あ", "latest prompt should stay visible below the title")
end
check_header()
key("Gzb")
check_header()
assert(api.nvim_win_get_height(input_win) == 8)
local function bubble_edge()
  return vim.fn.strdisplaywidth(api.nvim_buf_get_lines(transcript, 1, 2, false)[1])
end
assert(bubble_edge() == api.nvim_win_get_width(chat_win) - 3)
api.nvim_win_set_width(chat_win, 52)
vim.cmd.redraw()
vim.api.nvim_exec_autocmds("WinResized", {}) -- headless clients may not emit resize notifications
assert(bubble_edge() == api.nvim_win_get_width(chat_win) - 3)
assert(api.nvim_win_get_width(chat_win) == api.nvim_win_get_width(input_win))
check_header()
assert(api.nvim_buf_get_lines(editor_buf, 0, -1, false)[1] == "unsaved editor text")
local rendered = api.nvim_buf_get_lines(transcript, 0, -1, false)
for _, insert_key in ipairs({ "i", "I", "a", "A", "o", "O" }) do
  api.nvim_buf_set_lines(composer, 0, -1, false, { "draft" })
  api.nvim_win_set_cursor(input_win, { 1, 0 })
  key(insert_key .. "typed<Esc>")
  assert(api.nvim_get_current_win() == input_win and vim.deep_equal(api.nvim_buf_get_lines(composer, 0, -1, false), { "typeddraft" }), insert_key)
  assert(vim.deep_equal(api.nvim_buf_get_lines(transcript, 0, -1, false), rendered), "Transcript must not be edited")
  key("<Tab>")
end
key("<Tab>")
assert(api.nvim_get_current_win() == input_win)
api.nvim_buf_set_lines(composer, 0, -1, false, { "最初の送信" })
key("A<CR>second line<Esc>")
assert(vim.deep_equal(api.nvim_buf_get_lines(composer, 0, -1, false), { "最初の送信", "second line" }))
key("<CR>")
assert(api.nvim_get_current_line() == "")
api.nvim_buf_set_lines(composer, 0, -1, false, { "次の下書き" })
assert(vim.wait(2000, function()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and not vim.bo[buf].modifiable then
      local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      if text:find("ダミー応答", 1, true) then return true end
    end
  end
  return false
end))
assert(api.nvim_get_current_line() == "次の下書き")
local function bubble_body()
  return vim.trim(api.nvim_buf_get_lines(header, 2, 3, false)[1])
end
assert(bubble_body() == "最初の送信")
key("<CR>")
key("<C-c>")
assert(bubble_body() == "次の下書き")
key("<Tab>")
assert(not vim.bo.modifiable)
local text = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
assert(text:find("応答を停止しました。", 1, true))
assert(text:find("次の発言には影響しません", 1, true))
local function transcript_text()
  return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end
local function goto_text(fragment)
  for row, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find(fragment, 1, true) then
      api.nvim_win_set_cursor(0, { row, 0 })
      return
    end
  end
  error("Missing fold: " .. fragment)
end
assert(transcript_text():find("> Edit", 1, true))
assert(transcript_text():find("> SubAgent -", 1, true))
assert(transcript_text():find("1,697 tokens", 1, true))
assert(not transcript_text():find("発言の境界を確認", 1, true))
goto_text("> Edit")
key("<CR>")
assert(transcript_text():find("README.md の章を更新", 1, true))
assert(not transcript_text():find("発言の境界を確認", 1, true))
goto_text("> SubAgent -")
key("<CR>")
assert(transcript_text():find("発言の境界を確認", 1, true))
key("<CR>")
assert(not transcript_text():find("発言の境界を確認", 1, true))
assert(transcript_text():find("README.md の章を更新", 1, true))
key("<Esc>")
assert(#api.nvim_list_wins() == 1 and api.nvim_get_current_win() == editor)
assert(api.nvim_win_get_buf(editor) == editor_buf and vim.bo[editor_buf].modified)
print("ChatPreview: split layout, reflow, isolated Markdown, independent composer, send, cancel, close passed")
