local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(
      ("%s\n  expected: %s\n  actual:   %s"):format(
        msg or "assert_eq failed",
        vim.inspect(expected),
        vim.inspect(actual)
      ),
      2
    )
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg or "assert_true failed", 2)
  end
end

local function write_file(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(content)
  f:close()
end

local passed = 0
local failed = 0

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print(("PASS: %s"):format(name))
  else
    failed = failed + 1
    print(("FAIL: %s\n  %s"):format(name, tostring(err)))
  end
end

local tmp_root = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(tmp_root, "p")

local orig_cwd = vim.fn.getcwd()
local orig_oldfiles = vim.v.oldfiles

local function run_all()
  -- 1. Pure core/layout.lua test with _G.vim removed to guarantee zero vim/vim.api dependency
  test("core/layout builds pure model without vim.api or outer layers", function()
    local saved_vim = _G.vim
    _G.vim = nil
    local ok, result_or_err = pcall(function()
      -- Load directly via loadfile so Neovim's rtp require-loader is bypassed while _G.vim is nil
      local chunk = assert(loadfile("lua/startup/core/layout.lua"))
      local layout = chunk()

      -- Ensure core does not pull in buffer or mru
      assert(package.loaded["startup.buffer"] == nil, "core must not load buffer")
      assert(package.loaded["startup.mru"] == nil, "core must not load mru")

      -- Ensure default_actions was removed and default actions is empty
      assert(layout.default_actions == nil, "default_actions must be removed")
      local default_model = layout.build({ header = { "  H" }, mru_cwd = {}, mru_all = {} })
      assert(next(default_model.keymaps) == nil, "default actions should be empty")

      -- Build with 15 MRU items and explicit actions to test 0-9 + a-z overflow and reserved key skipping
      local cwd_items = {}
      for i = 1, 6 do
        cwd_items[i] = { path = "/repo/file_" .. i .. ".lua", display = "file_" .. i .. ".lua" }
      end
      local all_items = {}
      for i = 1, 9 do
        all_items[i] = { path = "/other/doc_" .. i .. ".md", display = "~/other/doc_" .. i .. ".md" }
      end

      local model = layout.build({
        header = { "  MY HEADER" },
        actions = {
          { key = "s", label = "Restore session", action = "<cmd>SessionRestore<CR>" },
          { key = "e", label = "New file", action = "<cmd>enew<CR>" },
          { key = "q", label = "Quit", action = "<cmd>qa<CR>" },
        },
        mru_cwd = cwd_items,
        mru_all = all_items,
        cwd = "~/repo",
      })

      assert(type(model.lines) == "table" and #model.lines > 0, "lines must be non-empty")
      assert(type(model.keymaps) == "table", "keymaps must be a table")
      assert(type(model.highlights) == "table" and #model.highlights > 0, "highlights must be non-empty")

      -- Configured actions: s, e, q
      assert(model.keymaps["s"] and model.keymaps["s"].label == "Restore session", "missing 's' action")
      assert(model.keymaps["e"] and model.keymaps["e"].label == "New file", "missing 'e' action")
      assert(model.keymaps["q"] and model.keymaps["q"].label == "Quit", "missing 'q' action")

      -- First 10 MRU items get 0-9
      for d = 0, 9 do
        local k = tostring(d)
        assert(model.keymaps[k] ~= nil, "missing digit MRU key " .. k)
        assert(model.keymaps[k].action.type == "open_file", "MRU action should be open_file")
      end
      assert(model.keymaps["0"].action.path == "/repo/file_1.lua", "key 0 should map to first mru_cwd")
      assert(model.keymaps["5"].action.path == "/repo/file_6.lua", "key 5 should map to 6th mru_cwd")
      assert(model.keymaps["6"].action.path == "/other/doc_1.md", "key 6 should map to first mru_all")

      -- Overflow items get a, b, c, d, f (skipping 'e' because 'e' is New file)
      assert(model.keymaps["a"].action.path == "/other/doc_5.md", "key a should map to 11th MRU item")
      assert(model.keymaps["b"].action.path == "/other/doc_6.md", "key b should map to 12th MRU item")
      assert(model.keymaps["c"].action.path == "/other/doc_7.md", "key c should map to 13th MRU item")
      assert(model.keymaps["d"].action.path == "/other/doc_8.md", "key d should map to 14th MRU item")
      assert(model.keymaps["f"].action.path == "/other/doc_9.md", "key f should skip reserved 'e' action")
      assert(model.keymaps["e"].label == "New file", "action 'e' must remain New file")

      -- Verify navigation keys are not stolen
      assert(model.keymaps["h"] == nil and model.keymaps["j"] == nil, "navigation keys must not be bound")

      -- Verify all highlight ranges stay within line bounds
      for _, hl in ipairs(model.highlights) do
        local text = model.lines[hl.line + 1]
        assert(text ~= nil, "highlight line out of range")
        assert(hl.col_start >= 0 and hl.col_end <= #text and hl.col_start < hl.col_end, "invalid highlight range")
        assert(type(hl.hl_group) == "string" and #hl.hl_group > 0, "invalid hl_group")
      end

      -- Empty sections should omit MRU headings cleanly
      local minimal = layout.build({
        header = {},
        actions = { { key = "x", label = "Run X", action = "echo 'x'" } },
        mru_cwd = {},
        mru_all = {},
      })
      assert(minimal.keymaps["x"].label == "Run X", "custom action x should exist")
      assert(minimal.keymaps["s"] == nil, "default actions should not appear when custom actions supplied")
      for _, line in ipairs(minimal.lines) do
        assert(not line:find("MRU", 1, true), "MRU header must not appear when lists are empty")
      end

      return true
    end)
    _G.vim = saved_vim
    assert_true(ok, "pure core/layout test failed: " .. tostring(result_or_err))
  end)

  -- 2. mru.lua Windows-safe normalization & cwd/all splitting tests
  test("mru normalizes Windows paths, filters missing files, and splits without duplicates", function()
    local mru = require("startup.mru")

    -- Pure normalization checks
    assert_eq(mru.normalize_path("c:\\Users\\Alice\\proj\\init.lua"), "C:/Users/Alice/proj/init.lua")
    assert_eq(mru.normalize_path("\\\\server\\share\\dir\\file.txt"), "//server/share/dir/file.txt")
    assert_eq(mru.normalize_path("C:\\"), "C:/")
    assert_eq(mru.normalize_path("oil:///tmp/dir"), nil)
    assert_eq(mru.normalize_path("term://zsh"), nil)
    assert_eq(mru.normalize_path("~/dev/a.lua", { home = "C:\\Users\\Alice" }), "C:/Users/Alice/dev/a.lua")

    -- Windows case-insensitive cwd boundary check
    local in_dir, rel = mru.is_under_dir("C:/Users/Alice/Proj/src/main.lua", "c:/users/alice/proj", true)
    assert_true(in_dir, "case-insensitive Windows match should succeed")
    assert_eq(rel, "src/main.lua")

    local not_in_dir = mru.is_under_dir("C:/Users/Alice/Proj-Other/main.lua", "c:/users/alice/proj", true)
    assert_eq(not_in_dir, false, "sibling directory with shared prefix must not match cwd")

    -- Real temporary files on disk
    local proj_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "proj"))
    local other_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "proj-other"))
    local sub_dir = vim.fs.normalize(vim.fs.joinpath(proj_dir, "subdir"))
    vim.fn.mkdir(sub_dir, "p")
    vim.fn.mkdir(other_dir, "p")

    local f_cwd_1 = vim.fs.normalize(vim.fs.joinpath(proj_dir, "a.lua"))
    local f_cwd_2 = vim.fs.normalize(vim.fs.joinpath(sub_dir, "b.lua"))
    local f_other_1 = vim.fs.normalize(vim.fs.joinpath(other_dir, "c.lua"))
    local f_missing = vim.fs.normalize(vim.fs.joinpath(proj_dir, "missing.lua"))

    write_file(f_cwd_1, "-- a\n")
    write_file(f_cwd_2, "-- b\n")
    write_file(f_other_1, "-- c\n")

    local fake_oldfiles = {
      f_missing,
      sub_dir, -- directory should be ignored
      f_cwd_1:gsub("/", "\\"), -- backslash variant
      f_cwd_1, -- duplicate
      f_cwd_2,
      f_other_1,
      "oil://" .. proj_dir,
    }

    local collected = mru.collect({
      oldfiles = fake_oldfiles,
      cwd = proj_dir,
      limit = 5,
      home = tmp_root,
    })

    assert_eq(#collected.mru_cwd, 2, "should collect 2 existing cwd files")
    assert_eq(collected.mru_cwd[1].display, "a.lua")
    assert_eq(collected.mru_cwd[2].display, "subdir/b.lua")

    assert_eq(#collected.mru_all, 1, "should collect 1 non-duplicate other file")
    assert_eq(collected.mru_all[1].display, "~/proj-other/c.lua")
  end)

  test("mru.collect skips unnecessary is_file calls once mru_all is full and skips UNC paths on Windows", function()
    local mru = require("startup.mru")

    local stat_calls = {}
    local collected = mru.collect({
      oldfiles = {
        "\\\\server\\share\\slow.lua",
        "//other-server/share/slow2.lua",
        "C:/other/1.lua",
        "C:/other/2.lua",
        "C:/other/3.lua", -- should NOT be stat'd because mru_all is already full and not in cwd
        "C:/proj/inside1.lua", -- SHOULD be stat'd because mru_cwd still needs items
        "C:/other/4.lua", -- should NOT be stat'd
        "C:/proj/inside2.lua", -- SHOULD be stat'd
        "C:/proj/inside3.lua", -- loop breaks before reaching this since both lists are full
      },
      cwd = "C:/proj",
      home = "C:/Users/Alice",
      limit = 2,
      is_windows = true,
      is_file = function(path)
        stat_calls[#stat_calls + 1] = path
        return true
      end,
    })

    assert_eq(#collected.mru_all, 2, "mru_all should reach limit")
    assert_eq(#collected.mru_cwd, 2, "mru_cwd should reach limit")
    assert_eq(#stat_calls, 4, "is_file must be skipped for UNC paths and non-cwd entries after mru_all is full")
    assert_eq(stat_calls[1], "C:/other/1.lua")
    assert_eq(stat_calls[2], "C:/other/2.lua")
    assert_eq(stat_calls[3], "C:/proj/inside1.lua")
    assert_eq(stat_calls[4], "C:/proj/inside2.lua")
  end)

  -- Source plugin/startup.lua explicitly (in -u NONE mode plugin/ is not auto-sourced).
  vim.cmd("runtime plugin/startup.lua")

  -- 3. Command registration test
  test("plugin/startup.lua registers :Startup command", function()
    local cmds = vim.api.nvim_get_commands({})
    assert_true(cmds.Startup ~= nil, ":Startup user command should be registered")
  end)

  -- 4. open(), buffer properties, no hardcoded keymaps, public nav/activate/bind_item_keys API, and window option restoration
  test("open() creates readonly scratch buffer without hardcoded keymaps and supports public API + clean close", function()
    local startup = require("startup")
    local proj_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "proj"))
    local f_cwd_1 = vim.fs.normalize(vim.fs.joinpath(proj_dir, "a.lua"))
    local f_cwd_2 = vim.fs.normalize(vim.fs.joinpath(proj_dir, "subdir", "b.lua"))
    local f_other_1 = vim.fs.normalize(vim.fs.joinpath(tmp_root, "proj-other", "c.lua"))

    vim.cmd("cd " .. vim.fn.fnameescape(proj_dir))
    vim.v.oldfiles = { f_cwd_1, f_cwd_2, f_other_1 }

    -- Configure known user window options before opening dashboard
    local win = vim.api.nvim_get_current_win()
    vim.wo[win].number = true
    vim.wo[win].relativenumber = true
    vim.wo[win].signcolumn = "yes"

    local custom_called = false
    startup.setup({
      mru_limit = 5,
      auto_open = true,
      actions = {
        { key = "s", label = "Restore session", action = function() custom_called = true end },
        { key = "e", label = "New file", action = "<cmd>enew<CR>" },
        { key = "q", label = "Quit", action = "<cmd>qa<CR>" },
      },
    })

    -- Verify VimEnter autocmd registered when auto_open = true
    local autocmds = vim.api.nvim_get_autocmds({ group = "Startup", event = "VimEnter" })
    assert_eq(#autocmds, 1, "setup({ auto_open = true }) should register VimEnter autocmd")

    -- Verify ColorScheme autocmd registered for highlights
    local hl_autocmds = vim.api.nvim_get_autocmds({ group = "StartupHighlights", event = "ColorScheme" })
    assert_eq(#hl_autocmds, 1, "ColorScheme autocmd should be registered for startup highlights")

    local buf, model = startup.open()

    assert_true(vim.api.nvim_buf_is_valid(buf), "dashboard buffer must be valid")
    assert_eq(vim.api.nvim_get_current_buf(), buf, "dashboard buffer should be current")
    assert_eq(vim.bo[buf].buftype, "nofile")
    assert_eq(vim.bo[buf].filetype, "startup")
    assert_eq(vim.bo[buf].modifiable, false)
    assert_eq(vim.bo[buf].buflisted, false)
    assert_eq(vim.wo[win].number, false)
    assert_eq(vim.wo[win].relativenumber, false)
    assert_eq(vim.wo[win].signcolumn, "no")

    -- Verify buffer lines contain actions & MRU entries
    local rendered = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    assert_true(rendered:find("[s] Restore session", 1, true) ~= nil, "buffer should render Restore session")
    assert_true(rendered:find("[e] New file", 1, true) ~= nil, "buffer should render New file")
    assert_true(rendered:find("[q] Quit", 1, true) ~= nil, "buffer should render Quit")
    assert_true(rendered:find("[0] a.lua", 1, true) ~= nil, "buffer should render cwd MRU 0")
    assert_true(rendered:find("[1] subdir/b.lua", 1, true) ~= nil, "buffer should render cwd MRU 1")
    assert_true(rendered:find("[2] ", 1, true) ~= nil, "buffer should render global MRU 2")

    -- Verify no buffer-local keymaps are hardcoded by default
    assert_eq(#vim.api.nvim_buf_get_keymap(buf, "n"), 0, "buffer.render must not hardcode buffer keymaps")

    -- Test public navigation helpers
    local first_row = vim.api.nvim_win_get_cursor(win)[1]
    startup.move_next(buf)
    local second_row = vim.api.nvim_win_get_cursor(win)[1]
    assert_true(second_row > first_row, "move_next should advance cursor to next item")
    startup.move_prev(buf)
    assert_eq(vim.api.nvim_win_get_cursor(win)[1], first_row, "move_prev should return to previous item")
    startup.move_last(buf)
    local last_row = vim.api.nvim_win_get_cursor(win)[1]
    assert_true(last_row > second_row, "move_last should jump to last item")
    startup.move_first(buf)
    assert_eq(vim.api.nvim_win_get_cursor(win)[1], first_row, "move_first should jump to first item")

    -- Opt-in bind_item_keys registers action & MRU shortcuts
    startup.bind_item_keys(buf)
    local maps = {}
    for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      maps[km.lhs] = km
    end
    assert_true(maps["s"] ~= nil, "keymap 's' should be registered by bind_item_keys")
    assert_true(maps["e"] ~= nil, "keymap 'e' should be registered by bind_item_keys")
    assert_true(maps["q"] ~= nil, "keymap 'q' should be registered by bind_item_keys")
    assert_true(maps["0"] ~= nil, "keymap '0' should be registered by bind_item_keys")
    assert_true(maps["1"] ~= nil, "keymap '1' should be registered by bind_item_keys")
    assert_true(maps["2"] ~= nil, "keymap '2' should be registered by bind_item_keys")
    assert_eq(maps["j"], nil, "navigation key 'j' must not be bound by bind_item_keys")
    assert_eq(maps["<CR>"], nil, "'<CR>' must not be bound by bind_item_keys")

    -- Trigger shortcut '0' callback to open f_cwd_1
    maps["0"].callback()
    assert_eq(vim.api.nvim_buf_is_valid(buf), false, "dashboard buffer should close cleanly after opening MRU file")
    assert_eq(
      vim.fs.normalize(vim.api.nvim_buf_get_name(0)):lower(),
      f_cwd_1:lower(),
      "shortcut '0' should open first MRU file"
    )
    assert_eq(vim.wo[win].number, true, "window number option should be restored after leaving dashboard")
    assert_eq(vim.wo[win].relativenumber, true, "window relativenumber should be restored")
    assert_eq(vim.wo[win].signcolumn, "yes", "window signcolumn should be restored")

    -- Re-open via :Startup command twice in a row (verifying saved win opts are preserved)
    vim.cmd("Startup")
    local buf_first_reopen = vim.api.nvim_get_current_buf()
    vim.cmd("Startup")
    local buf2 = vim.api.nvim_get_current_buf()
    assert_eq(vim.api.nvim_buf_is_valid(buf_first_reopen), false, "reopening :Startup should wipe previous dashboard buffer")
    assert_eq(vim.bo[buf2].filetype, "startup", ":Startup should open dashboard")

    -- Move cursor to the 's' action line and invoke startup.activate(); action does not switch buffer, so buf2 stays open
    local s_line = model.keymaps["s"].line
    vim.api.nvim_win_set_cursor(win, { s_line, 2 })
    startup.activate(buf2)
    assert_eq(custom_called, true, "activate() should execute action on cursor line")
    assert_eq(vim.api.nvim_buf_is_valid(buf2), true, "dashboard should remain valid when action does not switch buffers")
    assert_eq(vim.api.nvim_get_current_buf(), buf2, "current buffer should remain dashboard when action does not switch buffers")

    -- Trigger 'e' (<cmd>enew<CR>) string action via bind_item_keys and verify clean close + editable new buffer
    startup.bind_item_keys(buf2)
    local e_map
    for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf2, "n")) do
      if km.lhs == "e" then
        e_map = km
        break
      end
    end
    assert_true(e_map ~= nil, "'e' map should exist after bind_item_keys")
    e_map.callback()
    assert_eq(vim.api.nvim_buf_is_valid(buf2), false, "dashboard should close cleanly after <cmd>enew<CR>")
    assert_eq(vim.bo[0].buftype, "", "new buffer after 'e' should have normal buftype")
    assert_eq(vim.bo[0].modifiable, true, "new buffer after 'e' should be modifiable")
    assert_eq(vim.wo[win].number, true, "window number option should be restored after 'e'")

    -- Verify auto_open = false clears VimEnter autocmd
    startup.setup({ auto_open = false })
    local autocmds_after = vim.api.nvim_get_autocmds({ group = "Startup", event = "VimEnter" })
    assert_eq(#autocmds_after, 0, "setup({ auto_open = false }) should remove VimEnter autocmd")
  end)

  -- 5. should_auto_open checks
  test("should_auto_open distinguishes empty unnamed buffer from non-empty or named buffer", function()
    local startup = require("startup")

    vim.cmd("enew!")
    assert_eq(startup.should_auto_open(), true, "empty unnamed buffer with no args should auto-open")

    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "hello" })
    assert_eq(startup.should_auto_open(), false, "non-empty buffer must not auto-open")

    vim.cmd("enew!")
    vim.api.nvim_buf_set_name(0, "named_test_buf.txt")
    assert_eq(startup.should_auto_open(), false, "named buffer must not auto-open")
  end)
end

local ok, top_err = pcall(run_all)

-- Restore environment and clean up temporary directory.
vim.v.oldfiles = orig_oldfiles
pcall(vim.cmd, "cd " .. vim.fn.fnameescape(orig_cwd))
pcall(vim.fn.delete, tmp_root, "rf")

if not ok then
  print("FATAL: " .. tostring(top_err))
  vim.cmd("cquit 1")
end

print(("Summary: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
