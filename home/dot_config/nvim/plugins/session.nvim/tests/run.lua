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

local function assert_deep_eq(actual, expected, msg)
  if not vim.deep_equal(actual, expected) then
    error(
      ("%s\n  expected: %s\n  actual:   %s"):format(
        msg or "assert_deep_eq failed",
        vim.inspect(expected),
        vim.inspect(actual)
      ),
      2
    )
  end
end

local function write_raw(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(content)
  f:close()
end

local function read_raw(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local content = f:read("*a")
  f:close()
  return content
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
local orig_notify = vim.notify
local orig_workspace = package.loaded["workspace"]
local orig_sessionoptions = vim.o.sessionoptions

local notifications = {}
vim.notify = function(msg, level)
  notifications[#notifications + 1] = { msg = msg, level = level }
end

local function run_all()
  test("core/model works in isolation with _G.vim = nil and without integrations/ or store", function()
    local saved_vim = _G.vim
    local ok, err = pcall(function()
      _G.vim = nil
      local model = dofile("lua/session/core/model.lua")

      assert(package.loaded["session.store"] == nil, "core must not load store")
      assert(package.loaded["session.integrations.workspace"] == nil, "core must not load integrations.workspace")

      local meta = model.build_metadata({
        workspace_file = "c:\\Users\\alice\\demo.code-workspace",
        extra = { chat_id = "abc-123", count = 2 },
      })
      assert(meta.workspace_file == "C:/Users/alice/demo.code-workspace", "workspace_file should be normalized")
      assert(meta.extra.chat_id == "abc-123" and meta.extra.count == 2, "extra table preserved")
      assert(model.has_metadata(meta) == true, "has_metadata should be true")
      assert(model.has_metadata({}) == false, "empty metadata should report false")

      local validated, val_err = model.validate_metadata(meta)
      assert(val_err == nil, "validate_metadata should succeed")
      assert(validated.workspace_file == meta.workspace_file, "validated metadata should match")

      local bad, bad_err = model.validate_metadata("not-a-table")
      assert(bad == nil and type(bad_err) == "string", "non-table metadata should return error")

      local bad_ws, bad_ws_err = model.validate_metadata({ workspace_file = 123 })
      assert(bad_ws == nil and type(bad_ws_err) == "string", "non-string workspace_file should return error")
    end)
    _G.vim = saved_vim
    assert_true(ok, err)
  end)

  test("Windows-safe path encoding and reversible decoding", function()
    local model = require("session.core.model")

    local cases = {
      "C:/Users/alice/Dev/my app",
      "C:\\Users\\alice\\Dev\\proj",
      "//server/share/folder",
      "feature/foo:bar*baz?qux<1>2|3\"4",
      "100% done",
      ".hidden",
      "trailing.",
      "..",
      "CON",
      "nul.txt",
      "COM1",
      "/home/user/project",
    }

    for _, raw in ipairs(cases) do
      local encoded, err = model.encode_filename(raw)
      assert_eq(err, nil, ("encode_filename failed for %q"):format(raw))
      assert_true(encoded ~= nil and encoded ~= "", "encoded filename must be non-empty")
      assert_eq(encoded:match('[<>:"/\\|%?%*]'), nil, ("encoded %q contains Windows-forbidden char"):format(encoded))
      assert_true(encoded:sub(1, 1) ~= ".", ("encoded %q must not start with dot"):format(encoded))
      assert_true(encoded:sub(-1) ~= ".", ("encoded %q must not end with dot"):format(encoded))

      local base = (encoded:match("^([^%.]+)") or encoded):lower()
      assert_true(
        base ~= "con" and base ~= "nul" and base ~= "com1",
        ("encoded %q must not have Windows reserved device name base"):format(encoded)
      )

      local decoded = model.decode_filename(encoded)
      assert_eq(decoded, raw, ("decode_filename roundtrip mismatch for %q"):format(raw))
      assert_eq(model.parse_session_filename(encoded .. ".vim"), raw, "parse_session_filename roundtrip")
    end

    assert_eq(model.parse_session_filename("foo.json"), nil, "non-.vim filename should return nil")

    local norm_win = model.normalize_path("c:\\Users\\alice\\Dev\\..\\proj\\")
    assert_eq(norm_win, "C:/Users/alice/proj", "Windows path normalization should uppercase drive and resolve ..")

    local norm_home = model.normalize_path("~/work/app", { home = "C:\\Users\\alice" })
    assert_eq(norm_home, "C:/Users/alice/work/app", "tilde expansion should use injected home")
  end)

  test("suppressed directory check supports exact, tilde, case-insensitive Windows, and /* glob", function()
    local model = require("session.core.model")
    local suppressed = { "~/", "/Users", "/", "/home", "C:/temp/*" }

    assert_true(
      model.is_suppressed_dir("C:/Users/alice", suppressed, { home = "C:/Users/alice", is_windows = true }),
      "home directory itself should be suppressed"
    )
    assert_eq(
      model.is_suppressed_dir("C:/Users/alice/project", suppressed, { home = "C:/Users/alice", is_windows = true }),
      false,
      "project under home must NOT be suppressed"
    )
    assert_true(
      model.is_suppressed_dir("/", suppressed, { home = "/home/u", is_windows = false }),
      "root / should be suppressed"
    )
    assert_true(
      model.is_suppressed_dir("/home", suppressed, { home = "/home/u", is_windows = false }),
      "/home should be suppressed"
    )
    assert_eq(
      model.is_suppressed_dir("/home/u/repo", suppressed, { home = "/home/u", is_windows = false }),
      false,
      "repo under /home/u must NOT be suppressed"
    )
    assert_true(
      model.is_suppressed_dir("c:\\temp\\scratch\\sub", suppressed, { home = "C:/Users/alice", is_windows = true }),
      "/* glob should match nested directory case-insensitively on Windows"
    )
  end)

  -- Source plugin/session.lua explicitly (in -u NONE mode plugin/ is not auto-sourced).
  vim.cmd("runtime plugin/session.lua")

  local session = require("session")
  local sessions_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "sessions"))
  local project_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "project-a"))
  local suppressed_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "suppressed-dir"))
  local file_a = vim.fs.normalize(vim.fs.joinpath(project_dir, "alpha.txt"))
  local file_b = vim.fs.normalize(vim.fs.joinpath(project_dir, "beta.txt"))

  vim.fn.mkdir(project_dir, "p")
  vim.fn.mkdir(suppressed_dir, "p")
  write_raw(file_a, "alpha line 1\nalpha line 2\n")
  write_raw(file_b, "beta line 1\n")

  test("suppressed dir guard blocks implicit save/restore while allowing explicit named sessions", function()
    notifications = {}
    session.setup({
      root_dir = sessions_dir,
      suppressed_dirs = { suppressed_dir },
    })

    vim.cmd("cd " .. vim.fn.fnameescape(suppressed_dir))
    assert_eq(session.save(), false, "implicit save in suppressed dir must return false")
    assert_eq(session.restore(), false, "implicit restore in suppressed dir must return false")
    assert_eq(#session.list(), 0, "suppressed implicit save must not create session file")

    assert_eq(session.save("explicit-ok"), true, "explicit named save should succeed even in suppressed dir")
    assert_deep_eq(session.list(), { "explicit-ok" }, "list() should include explicit named session")
    assert_eq(session.restore("explicit-ok"), true, "explicit named restore should succeed")
  end)

  test("sessionoptions is temporarily applied during write_session and restored afterwards", function()
    vim.o.sessionoptions = "buffers,curdir"
    session.setup({
      root_dir = sessions_dir,
      sessionoptions = "blank,buffers,curdir,tabpages",
    })
    assert_eq(vim.o.sessionoptions, "buffers,curdir", "setup() must not mutate vim.o.sessionoptions")

    vim.cmd("cd " .. vim.fn.fnameescape(project_dir))
    vim.cmd("silent! %bwipeout!")
    vim.cmd("edit " .. vim.fn.fnameescape(file_a))
    assert_eq(session.save("opts-test"), true)
    assert_eq(vim.o.sessionoptions, "buffers,curdir", "vim.o.sessionoptions must be restored after save()")
  end)

  test("save/restore roundtrip with temp dir, extra data hooks, workspace adapter, and user commands", function()
    local restored_extra_calls = {}
    local loaded_workspaces = {}
    local fake_ws_file = vim.fs.normalize(vim.fs.joinpath(tmp_root, "demo.code-workspace"))

    package.loaded["workspace"] = {
      current = function()
        return { file = fake_ws_file, name = "demo", folders = {} }
      end,
      load = function(path)
        loaded_workspaces[#loaded_workspaces + 1] = path
        return { file = path, name = "demo", folders = {} }, nil
      end,
    }

    session.setup({
      root_dir = sessions_dir,
      suppressed_dirs = { suppressed_dir },
      sessionoptions = "blank,buffers,curdir,help,tabpages,localoptions",
      save_extra_data = function(session_name)
        return { tag = "roundtrip", from = session_name }
      end,
      restore_extra_data = function(session_name, data)
        restored_extra_calls[#restored_extra_calls + 1] = { name = session_name, data = data }
      end,
    })

    vim.cmd("cd " .. vim.fn.fnameescape(project_dir))
    vim.cmd("silent! %bwipeout!")
    vim.cmd("edit " .. vim.fn.fnameescape(file_a))
    vim.cmd("vsplit " .. vim.fn.fnameescape(file_b))

    assert_eq(session.save(), true, "cwd-based save() should succeed")

    local model = require("session.core.model")
    local expected_name = model.normalize_path(project_dir)
    local paths = model.session_paths(sessions_dir, expected_name)
    assert_true(read_raw(paths.session_file) ~= nil, ".vim session file should exist")

    local meta_raw = read_raw(paths.meta_file)
    assert_true(meta_raw ~= nil, ".json sidecar metadata should exist")
    local decoded_meta = vim.json.decode(meta_raw)
    assert_eq(decoded_meta.workspace_file, fake_ws_file, "sidecar should record workspace_file")
    assert_deep_eq(
      decoded_meta.extra,
      { tag = "roundtrip", from = expected_name },
      "sidecar should record extra data table"
    )

    -- Clear editor state completely before restore
    vim.cmd("silent! %bwipeout!")
    assert_eq(#vim.api.nvim_list_wins(), 1, "should have single blank window before restore")

    assert_eq(session.restore(), true, "cwd-based restore() should succeed")

    local open_files = {}
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) then
        local bname = vim.api.nvim_buf_get_name(buf)
        if bname ~= "" then
          open_files[model.normalize_path(bname)] = true
        end
      end
    end
    assert_true(open_files[model.normalize_path(file_a)] == true, "alpha.txt should be restored")
    assert_true(open_files[model.normalize_path(file_b)] == true, "beta.txt should be restored")

    assert_eq(#loaded_workspaces, 1, "workspace.load should be called once on restore")
    assert_eq(loaded_workspaces[1], fake_ws_file, "workspace.load should receive saved workspace_file")

    assert_eq(#restored_extra_calls, 1, "restore_extra_data should be called once")
    assert_eq(restored_extra_calls[1].name, expected_name, "restore_extra_data should receive session name")
    assert_deep_eq(
      restored_extra_calls[1].data,
      { tag = "roundtrip", from = expected_name },
      "restore_extra_data should receive saved extra data"
    )

    -- Verify user commands exist and support spaces in session names (nargs = "*")
    local cmds = vim.api.nvim_get_commands({})
    assert_true(cmds.SessionSave ~= nil, ":SessionSave command should be defined")
    assert_true(cmds.SessionRestore ~= nil, ":SessionRestore command should be defined")

    vim.cmd("SessionSave work branch")
    local listed = session.list()
    local found_named = false
    for _, item in ipairs(listed) do
      if item == "work branch" then
        found_named = true
      end
    end
    assert_true(found_named, "list() should include :SessionSave named session with spaces")

    vim.cmd("silent! %bwipeout!")
    vim.cmd("SessionRestore work branch")
    assert_eq(#restored_extra_calls, 2, ":SessionRestore should trigger restore_extra_data")
    assert_eq(restored_extra_calls[2].name, "work branch")

    -- Restore returns false when session does not exist
    assert_eq(session.restore("does-not-exist-xyz"), false, "missing session restore should return false")

    package.loaded["workspace"] = nil
  end)

  test("generic transient cleanup, custom transient_filetypes/is_transient_buf, and restore hooks", function()
    package.loaded["workspace"] = nil
    local hook_log = {}

    session.setup({
      root_dir = sessions_dir,
      suppressed_dirs = { suppressed_dir },
      sessionoptions = "blank,buffers,curdir,help,tabpages,localoptions",
      transient_filetypes = { "custom_panel" },
      is_transient_buf = function(bufnr)
        return vim.api.nvim_buf_get_name(bufnr):find("[TransientTag]", 1, true) ~= nil
      end,
      before_restore = function(sname)
        hook_log[#hook_log + 1] = "before:" .. sname
      end,
      after_restore = function(sname)
        hook_log[#hook_log + 1] = "after:" .. sname
      end,
    })

    vim.cmd("cd " .. vim.fn.fnameescape(project_dir))
    vim.cmd("silent! %bwipeout!")
    vim.cmd("edit " .. vim.fn.fnameescape(file_a))
    assert_eq(session.save("hook-test"), true, "base session save should succeed")

    local model = require("session.core.model")
    local paths = model.session_paths(sessions_dir, "hook-test")
    local sess_content = assert(read_raw(paths.session_file))
    sess_content = sess_content
      .. "\n"
      .. "vsplit\n"
      .. "enew\n"
      .. "setlocal buftype=nofile filetype=custom_panel\n"
      .. "vsplit\n"
      .. "enew\n"
      .. "setlocal buftype=nofile filetype=checkhealth\n"
    write_raw(paths.session_file, sess_content)

    -- Open a transient buffer matching is_transient_buf and a floating window before restore
    vim.cmd("silent! %bwipeout!")
    vim.cmd("enew")
    vim.api.nvim_buf_set_name(0, "[TransientTag] scratch")
    local float_buf = vim.api.nvim_create_buf(false, true)
    local float_win = vim.api.nvim_open_win(float_buf, false, {
      relative = "editor",
      width = 10,
      height = 3,
      row = 1,
      col = 1,
    })

    assert_eq(session.restore("hook-test"), true, "restore with transient buffers and floating win should succeed")
    assert_deep_eq(hook_log, { "before:hook-test", "after:hook-test" }, "before/after hooks should run in order")

    if vim.api.nvim_win_is_valid(float_win) then
      pcall(vim.api.nvim_win_close, float_win, true)
    end

    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(buf) then
        local ft = vim.bo[buf].filetype
        local bname = vim.api.nvim_buf_get_name(buf)
        assert_true(ft ~= "checkhealth", "checkhealth buffer should be closed")
        assert_true(ft ~= "custom_panel", "custom_panel buffer should be closed")
        assert_true(bname:find("[TransientTag]", 1, true) == nil, "is_transient_buf target should be closed")
      end
    end
  end)
end

local ok, top_err = pcall(run_all)

-- Restore environment and clean up temporary directory.
vim.notify = orig_notify
package.loaded["workspace"] = orig_workspace
vim.o.sessionoptions = orig_sessionoptions
pcall(vim.cmd, "silent! %bwipeout!")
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
