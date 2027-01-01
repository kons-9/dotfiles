-- nvim --headless -u NONE -i NONE -l test/agent_chat_markdown.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api = vim.api
local markdown = require("agent_chat.ui.markdown")
local render = require("agent_chat.ui.render")
local function equal(got, expected)
  assert(vim.deep_equal(got, expected), ("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(got)))
end
local function text(rows)
  return table.concat(vim.tbl_map(function(row) return row.text end, rows), "\n")
end
local function marked(rows, group)
  local parts = {}
  for _, row in ipairs(rows) do
    for _, span in ipairs(row.spans or {}) do
      if span.hl == group then parts[#parts + 1] = row.text:sub(span.start + 1, span.finish) end
    end
  end
  return table.concat(parts)
end
local function assistant(body, width, streaming)
  return render.turn({ role = "assistant", text = body, time = "12:00", streaming = streaming }, width)
end

local source = "前 **日本語** と *italic*、~~cancelled~~、`**literal**`、[説明](https://example.com)"
local rows = assistant(source, 32)
local display = text(rows)
assert(not display:find("**日本語**", 1, true) and not display:find("https://example.com", 1, true))
equal(marked(rows, "ChatPreviewStrong"), "日本語")
equal(marked(rows, "ChatPreviewEmphasis"), "italic")
equal(marked(rows, "ChatPreviewStrike"), "cancelled")
equal(marked(rows, "ChatPreviewInlineCode"), "**literal**")
equal(marked(rows, "ChatPreviewLink"), "説明")
assert(text(assistant("**まだ受信中**", 80, true)):find("**まだ受信中**", 1, true))
assert(text(assistant("```text\n**not bold**\n```", 80)):find("**not bold**", 1, true))
assert(text(assistant("```lua\nunfinished", 80)):find("未閉じ", 1, true))
assert(marked(assistant("**次の返答**", 80), "ChatPreviewStrong") == "次の返答")
assert(text(assistant("\\*not italic\\*", 80)):find("*not italic*", 1, true))
assert(text(assistant("[local](file:///tmp/x)", 80)):find("[local](file:///tmp/x)", 1, true))
assert(text(assistant("> 引用\n1. [x] 完了", 80)):find("│ 引用", 1, true))
assert(text(assistant("> 引用\n1. [x] 完了", 80)):find("1. ☑ 完了", 1, true))

local table_source = "| 名前 | 結果 | 数 |\n| :--- | :---: | ---: |\n| **日本語** | `a\\|b` | 12 |\n\n続き"
local table_data = assert(markdown.tables(table_source)[1], "Expected a standalone GFM table")
equal(table_data.align, { "left", "center", "right" })
equal(table_data.last, 3)
local wide = assistant(table_source, 48)
assert(text(wide):find("┼", 1, true) and text(wide):find("続き", 1, true))
equal(marked(wide, "ChatPreviewStrong"), "日本語")
equal(marked(wide, "ChatPreviewInlineCode"), "a|b")
local narrow = assistant(table_source, 24)
assert(text(narrow):find("名前: 日本語", 1, true))
assert(text(narrow):find("結果: a|b", 1, true))
for _, turn in ipairs({ wide, narrow }) do
  for _, row in ipairs(turn) do assert(vim.fn.strdisplaywidth(row.text) <= (turn == wide and 48 or 24), row.text) end
end

vim.o.columns, vim.o.lines = 110, 32
test.setup_buffer_keymaps()
require("agent_chat").open()
api.nvim_feedkeys(vim.keycode("<Tab>"), "mx", false)
assert(vim.bo.filetype == "chat_preview_transcript")
local links = 0
vim.ui.open = function(url)
  equal(url, "https://commonmark.org/")
  links = links + 1
end
assert(links == 0, "opening a chat must not open model-provided URLs")
local ns = api.nvim_get_namespaces().chat_preview
local marks = api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
local link
for _, mark in ipairs(marks) do if mark[4].hl_group == "ChatPreviewLink" then link = mark end end
assert(link and link[4].end_col > link[3], "inline highlight was not placed")
api.nvim_win_set_cursor(0, { link[2] + 1, link[3] })
api.nvim_feedkeys("gx", "mx", false)
equal(links, 1)
print("AgentChat Markdown: formatting, UTF-8 ranges, responsive tables, isolated turns, and explicit web links passed")
