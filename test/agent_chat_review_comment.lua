-- nvim --headless -u NONE -i NONE -l test/agent_chat_review_comment.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api, fs = vim.api, vim.fs
local original_cwd = vim.fn.getcwd()
local tmp = vim.fn.tempname()
vim.env.XDG_STATE_HOME = fs.joinpath(tmp, "state")
local store = fs.joinpath(vim.fn.stdpath("state"), "agent_chat_review")
local review = require("agent_chat.ui.review_comments")

local function equal(actual, expected)
  assert(vim.deep_equal(actual, expected), ("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

local function keys(input)
  api.nvim_feedkeys(vim.keycode(input), "mx", false)
end

local ok, err = xpcall(function()
  local source_text = { "one", "two", "three" }
  vim.fn.mkdir(tmp, "p")
  api.nvim_set_current_dir(tmp)
  local file = fs.joinpath(tmp, "source.lua")
  equal(vim.fn.writefile({ "on disk" }, file), 0)
  vim.cmd.edit(file)
  local origin, source = api.nvim_get_current_win(), api.nvim_get_current_buf()
  api.nvim_buf_set_lines(source, 0, -1, false, source_text)
  api.nvim_win_set_cursor(origin, { 2, 1 })
  vim.o.autowrite = true -- Match the host configuration while checking source isolation.
  local source_tick = api.nvim_buf_get_changedtick(source)
  local source_io = 0
  api.nvim_create_autocmd({ "BufReadPre", "BufWritePre" }, {
    buffer = source, callback = function() source_io = source_io + 1 end,
  })
  vim.ui.input = function() error("New review comments must not use vim.ui.input") end
  vim.notify = function() end
  vim.cmd.runtime("plugin/agent_chat.lua")

  local function editor(location)
    local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    local config = api.nvim_win_get_config(win)
    equal(config.relative, "editor")
    assert(config.title[1][1]:find(location, 1, true), vim.inspect(config.title))
    equal(vim.bo[buf].buftype, "nofile")
    assert(vim.bo[buf].modifiable and not vim.bo[buf].readonly and not vim.bo[buf].buflisted)
    equal(api.nvim_buf_get_lines(buf, 0, -1, false), { "" })
    return win, buf
  end

  local function dismissed(win, buf)
    assert(not api.nvim_win_is_valid(win) and not api.nvim_buf_is_valid(buf))
    equal(api.nvim_get_current_win(), origin)
    equal(api.nvim_get_current_buf(), source)
    equal(api.nvim_get_mode().mode, "n")
    equal(api.nvim_buf_get_changedtick(source), source_tick)
    equal(api.nvim_buf_get_lines(source, 0, -1, false), source_text)
    assert(vim.bo[source].modified)
    equal(source_io, 0)
  end

  local function open_editor(input, visual)
    local checked, win, buf, mode
    api.nvim_create_user_command("CheckReviewCommentTest", function()
      mode = api.nvim_get_mode().mode
      checked, win, buf = pcall(editor, visual and "source.lua:2-3 (current)" or "source.lua:2 (current)")
    end, {})
    local open = visual and "Vk cm" or ":AgentChatReviewComment<CR>"
    -- Probe during the same key sequence, before feedkeys automatically leaves Insert mode.
    keys(open .. "<Cmd>CheckReviewCommentTest<CR>" .. input)
    api.nvim_del_user_command("CheckReviewCommentTest")
    assert(checked, win)
    equal(mode, "i")
    return win, buf
  end

  -- Standalone use: only buffer-local commands, no plugin-provided mappings.
  local win, buf = open_editor("discard<CR>this<Esc>")
  equal(api.nvim_buf_get_keymap(buf, "n"), {})
  equal(api.nvim_buf_get_keymap(buf, "i"), {})
  keys(":ReviewCommentCancel<CR>")
  dismissed(win, buf)
  assert(not vim.uv.fs_stat(store))

  win, buf = open_editor(" <Esc>:ReviewCommentSave<CR>")
  dismissed(win, buf)
  assert(not vim.uv.fs_stat(store))

  win, buf = open_editor("standalone<CR>second line<Esc>:ReviewCommentSave<CR>")
  dismissed(win, buf)
  local standalone = "source.lua:2 (current)\nstandalone\nsecond line"
  equal(assert(review.attachment()).text, standalone)
  local ns = assert(api.nvim_get_namespaces()["agent_chat.review_comments"])
  local marks = api.nvim_buf_get_extmarks(source, ns, 0, -1, { details = true })
  equal(#marks, 1)
  equal(marks[1][2], 1)
  assert(marks[1][4].virt_lines_above)
  equal(marks[1][4].virt_lines, { { { "💬 standalone", "DiagnosticHint" } }, { { "💬 second line", "DiagnosticHint" } } })
  local function unchanged()
    equal(assert(review.attachment()).text, standalone)
  end
  local commands = api.nvim_buf_get_commands(source, {})
  assert(not commands.ReviewCommentSave and not commands.ReviewCommentCancel)

  test.setup_global_keymaps()
  test.setup_buffer_keymaps()
  win, buf = open_editor("external close<Esc>:close<CR>")
  dismissed(win, buf)
  unchanged()

  for _, cancel in ipairs({ "<Esc>", "q" }) do
    win, buf = open_editor("discard<Esc>")
    equal(api.nvim_get_current_win(), win)
    equal(api.nvim_get_mode().mode, "n")
    equal(api.nvim_get_current_line(), "discard")
    keys(cancel)
    dismissed(win, buf)
    unchanged()
  end

  -- Close safely if the source window went away while the float was open.
  vim.cmd.split()
  local other_origin = api.nvim_get_current_win()
  win, buf = open_editor("discard without source window<Esc>")
  api.nvim_win_close(other_origin, true)
  keys("q")
  dismissed(win, buf)
  unchanged()

  -- The configured Visual mapping preserves the range, and ordinary Enter inserts a newline.
  api.nvim_win_set_cursor(origin, { 3, 0 })
  win, buf = open_editor("first<CR>second<C-CR>", true)
  dismissed(win, buf)
  equal(api.nvim_win_get_cursor(origin), { 2, 0 })
  local expected = { standalone, "source.lua:2-3 (current)\nfirst\nsecond" }

  for _, save in ipairs({ "<C-CR>", "<CR>" }) do
    local text = "Normal " .. save:gsub("[<>]", "")
    win, buf = open_editor(text .. "<Esc>" .. save)
    dismissed(win, buf)
    expected[#expected + 1] = "source.lua:2 (current)\n" .. text
  end
  local parts = vim.split(assert(review.attachment()).text, "\n\n", { plain = true })
  table.sort(parts)
  table.sort(expected)
  equal(parts, expected)
  equal(vim.fn.readfile(file), { "on disk" })
end, debug.traceback)
api.nvim_set_current_dir(original_cwd)
vim.fn.delete(tmp, "rf")
assert(ok, err)
print("AgentChat review comment float: multiline editing, host keymaps, standalone commands, cancellation, and source isolation passed")
