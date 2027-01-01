-- nvim --headless -u NONE -i NONE -l test/agent_chat_review.lua
dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api, uv, fs = vim.api, vim.uv, vim.fs
local original_cwd = vim.fn.getcwd()
local review = require("agent_chat.ui.review_comments")
local tmp = vim.fn.tempname()
vim.env.XDG_STATE_HOME = fs.joinpath(tmp, "state")
local store = fs.joinpath(vim.fn.stdpath("state"), "agent_chat_review")

local function equal(actual, expected)
  assert(vim.deep_equal(actual, expected), ("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

local function contains(text, expected)
  assert(text:find(expected, 1, true), ("missing %q in %q"):format(expected, text))
end

local function attachment(cwd)
  local result = assert(review.attachment(cwd))
  equal(result.label, "Code review")
  return result.text
end

local function empty(cwd)
  local result, err = review.attachment(cwd)
  equal(result, nil)
  contains(err, "No saved review comments")
end

local function snapshot()
  local files = {}
  for workspace, kind in fs.dir(store) do
    equal(kind, "directory")
    local dir = fs.joinpath(store, workspace)
    if vim.fn.has("win32") == 0 then equal(bit.band(assert(uv.fs_stat(dir)).mode, 63), 0) end
    for name, file_type in fs.dir(dir) do
      assert(name:match("^%x+%.json$"), "leftover temporary file: " .. name)
      equal(file_type, "file")
      local path = fs.joinpath(dir, name)
      local stat = assert(uv.fs_stat(path))
      if vim.fn.has("win32") == 0 then equal(bit.band(stat.mode, 63), 0) end
      files[path] = { bytes = vim.fn.readfile(path, "b"), mtime = stat.mtime, ino = stat.ino }
    end
  end
  return files
end

local function keys(input)
  api.nvim_feedkeys(vim.keycode(input), "mx", false)
end

local function annotations(buf)
  local ns = assert(api.nvim_get_namespaces()["agent_chat.review_comments"])
  local result = {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    equal(mark[3], 0)
    assert(mark[4].virt_lines_above)
    local lines = {}
    for _, line in ipairs(mark[4].virt_lines) do
      equal(line, { { line[1][1], "DiagnosticHint" } })
      lines[#lines + 1] = line[1][1]
    end
    result[#result + 1] = { mark[2] + 1, lines }
  end
  return result
end

local input, notify
vim.notify = function(message) notify = message end
local function pending(opts, done)
  assert(not input, "a previous input is still open")
  input = { opts = opts, done = done }
end
require("agent_chat.ui.review_comment").open = function(location, save)
  pending({ location = location }, save)
end
vim.ui.input = pending
local function answer(text)
  assert(input, "expected an input prompt")
  local done = input.done
  input = nil
  done(text)
end

local ok, err = xpcall(function()
  local a, b, loose = fs.joinpath(tmp, "repo-a"), fs.joinpath(tmp, "repo-b"), fs.joinpath(tmp, "loose")
  local sub = fs.joinpath(a, "src")
  for _, dir in ipairs({ sub, b, loose }) do vim.fn.mkdir(dir, "p") end
  for _, dir in ipairs({ a, b }) do
    local result = vim.system({ "git", "init", "-q" }, { cwd = dir, text = true }):wait()
    assert(result.code == 0, result.stderr)
  end
  api.nvim_set_current_dir(sub)
  vim.cmd.runtime("plugin/agent_chat.lua")
  empty(a)
  assert(not uv.fs_stat(store), "reading an empty workspace must not create state")

  local source = api.nvim_get_current_buf()
  local file = fs.joinpath(sub, "example.lua")
  equal(vim.fn.writefile({ "on disk" }, file), 0)
  api.nvim_buf_set_name(source, file)
  api.nvim_buf_set_lines(source, 0, -1, false, { "one", "two", "three", "four" })
  vim.keymap.set({ "n", "x" }, "<F7>", review.comment)

  keys("<F7>")
  answer(nil)
  keys("<F7>")
  answer(" \t ")
  assert(not uv.fs_stat(store), "cancelled or empty inputs must not create state")
  equal(annotations(source), {})

  -- Capture backwards in a live Visual mapping; focus and cwd can change while input is pending.
  api.nvim_win_set_cursor(0, { 4, 0 })
  keys("Vkk<F7>")
  equal(assert(input).opts.location, "src/example.lua:2-4 (current)")
  equal(api.nvim_get_mode().mode, "n")
  local other = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(other, fs.joinpath(b, "other.lua"))
  api.nvim_set_current_buf(other)
  api.nvim_set_current_dir(b)
  answer("visual range\nsecond line")
  equal(attachment(a), "src/example.lua:2-4 (current)\nvisual range\nsecond line")
  equal(annotations(source), { { 2, { "💬 visual range", "💬 second line" } } })
  equal(annotations(other), {})
  empty(b)

  -- Normal mode must ignore the saved Visual marks from the previous mapping.
  api.nvim_set_current_buf(source)
  api.nvim_win_set_cursor(0, { 1, 0 })
  keys("<F7>")
  equal(assert(input).opts.location, "src/example.lua:1 (current)")
  answer("normal line")
  vim.o.selection = "exclusive"
  api.nvim_win_set_cursor(0, { 1, 1 })
  keys("vj0<F7>")
  equal(assert(input).opts.location, "src/example.lua:1 (current)")
  answer(nil)
  vim.o.selection = "inclusive"
  api.nvim_set_current_buf(other)
  keys("<F7>")
  answer("other workspace only")
  equal(attachment(b), "other.lua:1 (current)\nother workspace only")

  local base_lines = { "base one", "base two", "base three" }
  local change = { repo_root = a, path = "src/example.lua", abs_path = file }
  local function open_base()
    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(buf, "ai-review://repo-a/HEAD/src/example.lua")
    api.nvim_buf_set_lines(buf, 0, -1, false, base_lines)
    vim.bo[buf].readonly = true
    vim.bo[buf].modifiable = false
    vim.b[buf].ai_review_change = change
    api.nvim_win_set_buf(0, buf)
    return buf
  end
  vim.b[source].ai_review_change = change -- AiReview also tags its editable pane.
  local base = open_base()
  equal(annotations(base), {})
  keys("<C-v>j<F7>")
  equal(assert(input).opts.location, "src/example.lua:1-2 (base)")
  local base_tick = api.nvim_buf_get_changedtick(base)
  answer("base pane")
  equal(annotations(base), { { 1, { "💬 base pane" } } })
  equal(api.nvim_buf_get_lines(base, 0, -1, false), base_lines)
  equal(api.nvim_buf_get_changedtick(base), base_tick)
  equal(annotations(source), { { 1, { "💬 normal line" } }, { 2, { "💬 visual range", "💬 second line" } } })
  equal(annotations(other), { { 1, { "💬 other workspace only" } } })

  local before = snapshot()
  local text = attachment(sub)
  contains(text, "src/example.lua:2-4 (current)\nvisual range\nsecond line")
  contains(text, "src/example.lua:1 (current)\nnormal line")
  contains(text, "src/example.lua:1-2 (base)\nbase pane")
  assert(not text:find("other workspace", 1, true))
  package.loaded["agent_chat.ui.review_comments"] = nil
  review = require("agent_chat.ui.review_comments")
  review.setup()
  api.nvim_buf_delete(base, { force = true })
  base = open_base()
  equal(annotations(base), { { 1, { "💬 base pane" } } })
  equal(attachment(a), text)
  equal(snapshot(), before)
  equal(vim.fn.readfile(file), { "on disk" })
  assert(vim.bo[source].modified)
  assert(not uv.fs_stat(fs.joinpath(b, "other.lua")), "comment must not write its source buffer")

  local alias = fs.joinpath(tmp, "alias")
  local flags = vim.fn.has("win32") == 1 and { junction = true } or nil
  assert(uv.fs_symlink(a, alias, flags))
  equal(attachment(fs.joinpath(alias, "src")), text)

  local function select_comment(cwd, needle, action)
    local calls = 0
    vim.ui.select = function(items, opts, done)
      calls = calls + 1
      if calls == 1 then
        for _, item in ipairs(items) do
          if opts.format_item(item):find(needle, 1, true) then return done(item) end
        end
        error("comment was not listed: " .. needle)
      end
      equal(items, { "Edit", "Delete" })
      done(action)
    end
    review.list(cwd)
    equal(calls, 2)
  end
  select_comment(sub, "visual range", "Edit")
  equal(assert(input).opts.default, "visual range\nsecond line")
  answer(nil)
  equal(snapshot(), before)
  equal(annotations(source), { { 1, { "💬 normal line" } }, { 2, { "💬 visual range", "💬 second line" } } })
  select_comment(a, "visual range", "Edit")
  answer("updated range")
  text = attachment(sub)
  contains(text, "src/example.lua:2-4 (current)\nupdated range")
  assert(not text:find("visual range", 1, true))
  local current_annotations = { { 1, { "💬 normal line" } }, { 2, { "💬 updated range" } } }
  equal(annotations(source), current_annotations)
  equal(annotations(base), { { 1, { "💬 base pane" } } })
  select_comment(a, "base pane", "Delete")
  equal(annotations(base), {})
  equal(annotations(source), current_annotations)
  text = attachment(a)
  assert(not text:find("base pane", 1, true))
  contains(text, "updated range")
  equal(attachment(b), "other.lua:1 (current)\nother workspace only")

  api.nvim_set_current_dir(loose)
  local loose_file = fs.joinpath(loose, "loose.lua")
  equal(vim.fn.writefile({ "loose on disk" }, loose_file), 0)
  vim.cmd.edit(loose_file)
  local loose_buf = api.nvim_get_current_buf()
  keys("<F7>")
  answer("non-Git workspace")
  equal(attachment(), "loose.lua:1 (current)\nnon-Git workspace")
  equal(annotations(loose_buf), { { 1, { "💬 non-Git workspace" } } })
  api.nvim_buf_delete(loose_buf, { force = true })
  vim.cmd.edit(loose_file)
  loose_buf = api.nvim_get_current_buf()
  equal(annotations(loose_buf), { { 1, { "💬 non-Git workspace" } } })
  api.nvim_set_current_dir(tmp)
  equal(annotations(loose_buf), {})
  api.nvim_set_current_dir(loose)
  equal(annotations(loose_buf), { { 1, { "💬 non-Git workspace" } } })
  local cwd = vim.fn.getcwd()
  select_comment(nil, "non-Git workspace", "Delete")
  equal(annotations(loose_buf), {})
  empty(loose)
  equal(vim.fn.getcwd(), cwd)
  empty(tmp)

  api.nvim_set_current_buf(api.nvim_create_buf(false, true))
  keys("<F7>")
  equal(input, nil)
  contains(notify, "Open a file or an ai-review diff pane")
  equal(package.loaded["agent_chat.integrations.broker_client"], nil)
  equal(package.loaded.codecompanion, nil)
end, debug.traceback)
api.nvim_set_current_dir(original_cwd)
vim.fn.delete(tmp, "rf")
assert(ok, err)
print("AgentChat review: live capture, inline display and refresh, diff sides, workspace persistence, and read-only attachment passed")
