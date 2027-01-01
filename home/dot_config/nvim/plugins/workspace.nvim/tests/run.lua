local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(("%s\n  expected: %s\n  actual:   %s"):format(msg or "assert_eq failed", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg or "assert_true failed", 2)
  end
end

local function write_raw(path, content)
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
local orig_notify = vim.notify
local orig_ui_select = vim.ui.select

local notifications = {}
vim.notify = function(msg, level)
  notifications[#notifications + 1] = { msg = msg, level = level }
end

local function run_all()
  -- Build temporary fixture layout:
  -- tmp_root/
  --   workspaces/
  --     demo.code-workspace
  --     broken.code-workspace
  --     unterminated.code-workspace
  --   repo-a/
  --     .git/
  --     frontend/
  --     backend/
  --   repo-b-wt/
  --     .git (file, simulating worktree)
  --   plain-dir/
  --   cwd-dir/
  --     local.code-workspace
  --     nested/
  --       deep.code-workspace
  --       sub-repo/.git/
  local ws_dir = vim.fs.joinpath(tmp_root, "workspaces")
  local repo_a = vim.fs.normalize(vim.fs.joinpath(tmp_root, "repo-a"))
  local repo_a_fe = vim.fs.normalize(vim.fs.joinpath(repo_a, "frontend"))
  local repo_a_be = vim.fs.normalize(vim.fs.joinpath(repo_a, "backend"))
  local repo_b = vim.fs.normalize(vim.fs.joinpath(tmp_root, "repo-b-wt"))
  local plain_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "plain-dir"))
  local cwd_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "cwd-dir"))
  local nested_dir = vim.fs.normalize(vim.fs.joinpath(cwd_dir, "nested"))

  vim.fn.mkdir(vim.fs.joinpath(repo_a, ".git"), "p")
  vim.fn.mkdir(repo_a_fe, "p")
  vim.fn.mkdir(repo_a_be, "p")
  vim.fn.mkdir(repo_b, "p")
  write_raw(vim.fs.joinpath(repo_b, ".git"), "gitdir: /dummy/path\n")
  vim.fn.mkdir(plain_dir, "p")
  vim.fn.mkdir(vim.fs.joinpath(nested_dir, "sub-repo", ".git"), "p")

  local demo_ws_file = vim.fs.normalize(vim.fs.joinpath(ws_dir, "demo.code-workspace"))
  write_raw(
    demo_ws_file,
    "\239\187\191" .. [[
// Top-level line comment
{
  /* Multi-line
     block comment */
  "folders": [
    {
      "name": "FE // app /* keep */,]",
      "path": "../repo-a/frontend", // trailing comma + comment
    },
    {
      "path": "../repo-a/backend",
    },
    {
      "name": "Worktree Repo",
      "path": "]] .. repo_b:gsub("\\", "/") .. [[",
    },
    {
      "path": "../plain-dir",
    },
    {
      "name": "Missing",
      "path": "../does-not-exist",
    }, // trailing comma before closing bracket
  ],
  "settings": {
    "editor.tabSize": 2,
  }, /* trailing block comment */
}
]]
  )

  local local_ws_file = vim.fs.normalize(vim.fs.joinpath(cwd_dir, "local.code-workspace"))
  write_raw(local_ws_file, [[{ "folders": [{ "path": "../plain-dir" }] }]])

  local deep_ws_file = vim.fs.normalize(vim.fs.joinpath(nested_dir, "deep.code-workspace"))
  write_raw(deep_ws_file, [[{ "folders": [{ "path": "../../plain-dir" }] }]])

  local broken_ws_file = vim.fs.normalize(vim.fs.joinpath(ws_dir, "broken.code-workspace"))
  write_raw(broken_ws_file, [[{ "settings": {} }]])

  local unterminated_ws_file = vim.fs.normalize(vim.fs.joinpath(ws_dir, "unterminated.code-workspace"))
  write_raw(unterminated_ws_file, [[{ /* unclosed comment "folders": [] }]])

  local recent_file = vim.fs.normalize(vim.fs.joinpath(tmp_root, "state", "recent.json"))

  local events = {}
  local augroup = vim.api.nvim_create_augroup("WorkspaceTestGroup", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "WorkspaceChanged",
    callback = function(ev)
      events[#events + 1] = { data = ev.data }
    end,
  })

  test("core/ modules work in isolation with _G.vim = nil and without selector, storage, or integrations", function()
    local saved_vim = _G.vim
    local decoder = saved_vim.json.decode
    local ok, err = pcall(function()
      _G.vim = nil
      local jsonc = dofile("lua/workspace/core/jsonc.lua")
      local model = dofile("lua/workspace/core/model.lua")

      assert(package.loaded["workspace.selector"] == nil, "core must not load selector")
      assert(package.loaded["workspace.storage"] == nil, "core must not load storage")
      assert(package.loaded["workspace.integrations.git"] == nil, "core must not load integrations.git")

      -- decode must require explicit json_decode parameter
      local no_dec, no_dec_err = jsonc.decode('{"folders": []}')
      assert(no_dec == nil and type(no_dec_err) == "string", "jsonc.decode without decoder must fail")

      local decoded, dec_err = jsonc.decode(
        "\239\187\191// comment\n{ \"folders\": [ { \"path\": \"../a/fe\" }, { \"path\": \"../a/be\" }, { \"path\": \"../missing\" }, ], }",
        decoder
      )
      assert(dec_err == nil, "core jsonc.decode should succeed")
      assert(decoded ~= nil and #decoded.folders == 3, "decoded folders should have 3 entries")

      local existing = { ["/root/a/fe"] = true, ["/root/a/be"] = true }
      local state, build_err, warnings = model.build_state("/root/ws/pure.CODE-WORKSPACE", decoded, {
        is_dir = function(p)
          return existing[p] == true
        end,
        find_git_root = function(p)
          return p:match("^/root/a/") and "/root/a" or nil
        end,
        is_windows = false,
      })

      assert(build_err == nil, "core model.build_state should succeed")
      assert(state.name == "pure", "state.name should strip .code-workspace case-insensitively")
      assert(#state.folders == 2, "missing folder should be filtered via injected is_dir")
      assert(#warnings == 1, "missing folder should produce warning data instead of calling vim.notify")
      assert(#model.get_repos(state.folders, { is_windows = false }) == 1, "core get_repos should deduplicate")
      assert(model.get_paths(state.folders)[1] == "/root/a/fe", "core get_paths should return resolved paths")
    end)
    _G.vim = saved_vim
    assert_true(ok, err)
  end)

  -- Source plugin/workspace.lua explicitly (in -u NONE mode plugin/ is not auto-sourced).
  vim.cmd("runtime plugin/workspace.lua")

  local ws = require("workspace")
  ws.setup({ recent_file = recent_file })

  vim.cmd("cd " .. vim.fn.fnameescape(cwd_dir))

  test("fallback get_folders() uses cwd and does not auto-scan subdirectories", function()
    assert_eq(ws.current(), nil, "current() should be nil before load")
    local folders = ws.get_folders()
    assert_eq(#folders, 1, "fallback should return exactly 1 folder")
    assert_eq(folders[1].path, cwd_dir, "fallback path should be normalized cwd")
    assert_eq(folders[1].name, "cwd-dir", "fallback name should be basename(cwd)")
    assert_eq(folders[1].git_root, nil, "cwd-dir itself is not a git repo (nested sub-repo must not be scanned)")
    assert_eq(#ws.get_repos(), 0, "get_repos() should be empty when cwd has no git_root")
    assert_eq(ws.get_paths()[1], cwd_dir, "get_paths() should return cwd")
  end)

  test("JSONC parsing, relative path resolution, missing folder warning, and WorkspaceChanged on load", function()
    notifications = {}
    local state, err = ws.load(demo_ws_file)
    assert_eq(err, nil, "load should succeed without error")
    assert_true(state ~= nil, "load should return state")
    assert_eq(state.file, demo_ws_file, "state.file should be normalized absolute path")
    assert_eq(state.name, "demo", "state.name should strip .code-workspace")
    assert_eq(#state.folders, 4, "missing folder should be skipped leaving 4 valid folders")

    -- Check string containing comment/comma tokens survived intact
    assert_eq(state.folders[1].name, "FE // app /* keep */,]", "quoted comment-like string must be preserved")
    assert_eq(state.folders[1].path, repo_a_fe, "relative path resolved against workspace parent dir")
    assert_eq(state.folders[1].git_root, repo_a, "git_root detected for repo-a/frontend")

    assert_eq(state.folders[2].name, "backend", "default folder name should be basename")
    assert_eq(state.folders[2].path, repo_a_be, "relative path resolved for repo-a/backend")
    assert_eq(state.folders[2].git_root, repo_a, "git_root detected for repo-a/backend")

    assert_eq(state.folders[3].name, "Worktree Repo", "explicit folder name preserved")
    assert_eq(state.folders[3].path, repo_b, "absolute path preserved and normalized")
    assert_eq(state.folders[3].git_root, repo_b, "git_root detected for .git worktree file")

    assert_eq(state.folders[4].name, "plain-dir", "plain-dir basename")
    assert_eq(state.folders[4].path, plain_dir, "plain-dir normalized path")
    assert_eq(state.folders[4].git_root, nil, "plain-dir has nil git_root")

    -- Check warning emitted for missing folder
    local warned = false
    for _, n in ipairs(notifications) do
      if n.level == vim.log.levels.WARN and n.msg:find("does-not-exist", 1, true) then
        warned = true
      end
    end
    assert_true(warned, "should warn when skipping missing folder")

    -- Check WorkspaceChanged autocmd fired with state data
    assert_eq(#events, 1, "WorkspaceChanged should fire once on load")
    assert_true(events[1].data ~= nil, "WorkspaceChanged event data should contain state")
    assert_eq(events[1].data.name, "demo", "WorkspaceChanged event data.name should match")
    assert_eq(#events[1].data.folders, 4, "WorkspaceChanged event data.folders should match")
  end)

  test("get_folders(), get_repos() deduplication, and get_paths()", function()
    local folders = ws.get_folders()
    assert_eq(#folders, 4, "get_folders() should return 4 loaded folders")

    local repos = ws.get_repos()
    assert_eq(#repos, 2, "get_repos() should deduplicate repo-a subfolders and omit plain-dir")
    assert_eq(repos[1].git_root, repo_a, "first unique git_root should be repo-a")
    assert_eq(repos[2].git_root, repo_b, "second unique git_root should be repo-b-wt")

    local paths = ws.get_paths()
    assert_eq(#paths, 4, "get_paths() should return 4 paths")
    assert_eq(paths[1], repo_a_fe)
    assert_eq(paths[2], repo_a_be)
    assert_eq(paths[3], repo_b)
    assert_eq(paths[4], plain_dir)
  end)

  test("clear() resets state, fires WorkspaceChanged, and restores cwd fallback", function()
    ws.clear()
    assert_eq(ws.current(), nil, "current() should be nil after clear()")
    assert_eq(#events, 2, "WorkspaceChanged should fire on clear()")
    assert_eq(events[2].data, nil, "WorkspaceChanged data should be nil on clear()")

    local folders = ws.get_folders()
    assert_eq(#folders, 1, "get_folders() should fall back to cwd after clear()")
    assert_eq(folders[1].path, cwd_dir, "fallback folder path should be cwd")
  end)

  test("load() error handling for missing file, invalid folders, and unterminated comment", function()
    local s1, e1 = ws.load(vim.fs.joinpath(ws_dir, "nope.code-workspace"))
    assert_eq(s1, nil)
    assert_true(type(e1) == "string" and e1:find("not found", 1, true) ~= nil, "missing file should return error")

    local s2, e2 = ws.load(broken_ws_file)
    assert_eq(s2, nil)
    assert_true(type(e2) == "string" and e2:find("folders", 1, true) ~= nil, "missing folders array should return error")

    local s3, e3 = ws.load(unterminated_ws_file)
    assert_eq(s3, nil)
    assert_true(type(e3) == "string" and e3:find("unterminated", 1, true) ~= nil, "unterminated comment should return error")
  end)

  test("select() lists recent + direct cwd *.code-workspace (non-recursive) and loads selection", function()
    local seen_items = nil
    vim.ui.select = function(items, _opts, on_choice)
      seen_items = items
      -- Pick local.code-workspace (second item, after recent demo.code-workspace)
      on_choice(items[2])
    end

    ws.select()

    assert_true(seen_items ~= nil, "vim.ui.select should have been called")
    assert_eq(#seen_items, 2, "select should include recent demo + direct cwd local (and NOT nested/deep)")
    assert_eq(seen_items[1], demo_ws_file, "first candidate should be recent workspace")
    assert_eq(seen_items[2], local_ws_file, "second candidate should be direct cwd workspace")

    local cur = ws.current()
    assert_true(cur ~= nil, "select callback should load chosen workspace")
    assert_eq(cur.file, local_ws_file, "loaded workspace should be local.code-workspace")
    assert_eq(#cur.folders, 1)
    assert_eq(cur.folders[1].path, plain_dir)

    vim.ui.select = orig_ui_select
  end)

  test("storage.record_recent handles max_recent <= 1 and list_cwd_workspaces is case-insensitive", function()
    local storage = require("workspace.storage")
    local rec = vim.fs.normalize(vim.fs.joinpath(tmp_root, "state", "recent_edge.json"))
    storage.record_recent(rec, demo_ws_file, 5)
    storage.record_recent(rec, local_ws_file, 5)
    assert_eq(#storage.read_recent(rec), 2, "should keep 2 items when max_recent=5")

    storage.record_recent(rec, demo_ws_file, 1)
    local after_one = storage.read_recent(rec)
    assert_eq(#after_one, 1, "max_recent=1 should keep exactly 1 item")
    assert_eq(after_one[1], demo_ws_file, "max_recent=1 should keep newest item")

    storage.record_recent(rec, local_ws_file, 0)
    assert_eq(#storage.read_recent(rec), 0, "max_recent=0 should keep 0 items")

    local upper_dir = vim.fs.normalize(vim.fs.joinpath(tmp_root, "upper-ws"))
    local upper_ws = vim.fs.normalize(vim.fs.joinpath(upper_dir, "UPPER.CODE-WORKSPACE"))
    write_raw(upper_ws, [[{ "folders": [] }]])
    local listed = storage.list_cwd_workspaces(upper_dir)
    assert_eq(#listed, 1, "list_cwd_workspaces should match .CODE-WORKSPACE case-insensitively")
    assert_eq(listed[1], upper_ws)
  end)

  test("info() and user commands exist and execute cleanly", function()
    local cmds = vim.api.nvim_get_commands({})
    assert_true(cmds.WorkspaceLoad ~= nil, ":WorkspaceLoad should be defined")
    assert_true(cmds.WorkspaceClear ~= nil, ":WorkspaceClear should be defined")
    assert_true(cmds.WorkspaceInfo ~= nil, ":WorkspaceInfo should be defined")
    assert_true(cmds.WorkspaceSelect ~= nil, ":WorkspaceSelect should be defined")

    vim.cmd("WorkspaceLoad " .. vim.fn.fnameescape(demo_ws_file))
    assert_eq(ws.current().name, "demo", ":WorkspaceLoad should load workspace")

    local summary = ws.info()
    assert_true(summary:find("Workspace: demo", 1, true) ~= nil, "info() should include workspace name")
    assert_true(summary:find("Git repos: 2", 1, true) ~= nil, "info() should include git repo count")

    vim.cmd("WorkspaceInfo")
    vim.cmd("WorkspaceClear")
    assert_eq(ws.current(), nil, ":WorkspaceClear should clear workspace")
  end)

  vim.api.nvim_del_augroup_by_id(augroup)
end

local ok, top_err = pcall(run_all)

-- Restore environment and clean up temporary directory.
vim.notify = orig_notify
vim.ui.select = orig_ui_select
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
