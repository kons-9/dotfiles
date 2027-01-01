local source = debug.getinfo(1, "S").source
local script_path = source:sub(1, 1) == "@" and source:sub(2) or source
local tests_dir = vim.fs.dirname(vim.fn.fnamemodify(script_path, ":p"))
local plugin_root = vim.fs.dirname(tests_dir)

vim.opt.rtp:prepend(plugin_root)
package.path = table.concat({
  vim.fs.joinpath(plugin_root, "lua", "?.lua"),
  vim.fs.joinpath(plugin_root, "lua", "?", "init.lua"),
  package.path,
}, ";")

local core_pr = require("pr_review.core.pr")
local core_diff = require("pr_review.core.diff")
local git = require("pr_review.integrations.git")
local gh = require("pr_review.integrations.gh")
local picker = require("pr_review.picker")
local pr_review = require("pr_review")

local passed = 0
local failed = 0

local function assert_true(cond, msg)
  if not cond then
    error(msg or "assertion failed", 2)
  end
end

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s: expected %s, got %s", msg or "mismatch", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function run_test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    io.write(string.format("PASS: %s\n", name))
  else
    failed = failed + 1
    io.write(string.format("FAIL: %s\n  %s\n", name, tostring(err)))
  end
end

local function git_must(cwd, args)
  local out, err = git.run(cwd, args)
  assert_true(out ~= nil, string.format("git %s failed: %s", table.concat(args, " "), tostring(err)))
  return out
end

local function write_file(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(lines, path)
end

-- Create temporary test fixture: bare remote + local clone + simulated PR ref.
local tmp_root = git.normalize_path(vim.fn.tempname() .. "-pr-review-test")
local remote_dir = vim.fs.joinpath(tmp_root, "remote.git")
local local_repo = vim.fs.joinpath(tmp_root, "sample-repo")
local wt_root = vim.fs.joinpath(tmp_root, "worktrees")

local orig_cwd = vim.fn.getcwd()

local function setup_fixture()
  vim.fn.mkdir(tmp_root, "p")
  vim.fn.mkdir(remote_dir, "p")
  git_must(remote_dir, { "init", "--bare", "--initial-branch=main" })

  git_must(tmp_root, { "clone", remote_dir, local_repo })
  git_must(local_repo, { "config", "user.name", "PR Review Test" })
  git_must(local_repo, { "config", "user.email", "test@example.com" })
  git_must(local_repo, { "config", "core.autocrlf", "false" })

  -- Base commit on main.
  write_file(vim.fs.joinpath(local_repo, "README.md"), { "# Sample Repo" })
  write_file(vim.fs.joinpath(local_repo, "hello.lua"), {
    "local M = {}",
    "return M",
  })
  write_file(vim.fs.joinpath(local_repo, "to_delete.txt"), { "obsolete line" })
  write_file(vim.fs.joinpath(local_repo, "old_name.lua"), {
    "local renamed = true",
    "return renamed",
  })
  git_must(local_repo, { "add", "." })
  git_must(local_repo, { "commit", "-m", "Initial base commit" })
  git_must(local_repo, { "branch", "-M", "main" })
  git_must(local_repo, { "push", "-u", "origin", "main" })

  local base_oid = git_must(local_repo, { "rev-parse", "HEAD" })

  -- Simulated PR #42 commit on feature branch.
  git_must(local_repo, { "checkout", "-b", "feature/pr-42" })
  write_file(vim.fs.joinpath(local_repo, "hello.lua"), {
    "local M = {}",
    "function M.greet() return 'hi' end",
    "return M",
  })
  write_file(vim.fs.joinpath(local_repo, "src", "new_file.lua"), {
    "-- added in PR #42",
    "local x = 42",
    "return x",
  })
  vim.fs.rm(vim.fs.joinpath(local_repo, "to_delete.txt"), { force = true })
  git_must(local_repo, { "mv", "old_name.lua", "new_name.lua" })
  git_must(local_repo, { "add", "-A" })
  git_must(local_repo, { "commit", "-m", "PR #42 changes" })

  local head_oid = git_must(local_repo, { "rev-parse", "HEAD" })

  -- Push branch and simulated GitHub pull request ref to bare remote.
  git_must(local_repo, { "push", "origin", "feature/pr-42" })
  git_must(local_repo, { "push", "origin", "HEAD:refs/pull/42/head" })

  -- Return local clone to main and drop local PR branch so worktree must fetch it.
  git_must(local_repo, { "checkout", "main" })
  git_must(local_repo, { "branch", "-D", "feature/pr-42" })

  return {
    base_oid = base_oid,
    head_oid = head_oid,
  }
end

local function teardown_fixture()
  pcall(vim.fn.chdir, orig_cwd)
  -- Close buffers before removing temp directories on Windows.
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    end
  end
  pcall(vim.fs.rm, tmp_root, { recursive = true, force = true })
end

local ok_suite, suite_err = pcall(function()
  local fixture = setup_fixture()
  local expanded_wt_path = nil

  run_test("core layer has no dependency on integrations or editor/view modules", function()
    for _, rel in ipairs({ "lua/pr_review/core/pr.lua", "lua/pr_review/core/diff.lua" }) do
      local lines = vim.fn.readfile(vim.fs.joinpath(plugin_root, rel))
      local content = table.concat(lines, "\n")
      assert_true(not content:find("pr_review%.integrations"), rel .. " must not depend on integrations")
      assert_true(not content:find("pr_review%.picker"), rel .. " must not depend on picker")
      assert_true(not content:find("pr_review%.diff"), rel .. " must not depend on diff")
      assert_true(not content:find("pr_review%.readonly"), rel .. " must not depend on readonly")
      assert_true(not content:find("%f[%w]vim%."), rel .. " should stay pure Lua without vim.*")
    end
  end)

  run_test("core.pr normalizes PR metadata, builds dense base_candidates, and computes worktree paths", function()
    local normalized, err = core_pr.normalize_pr({
      number = "42",
      title = "Demo",
      baseRefName = "main",
      baseRefOid = "",
      author = { login = "octocat" },
    })
    assert_true(normalized ~= nil and err == nil, "normalize_pr failed")
    assert_eq(normalized.number, 42, "numeric string number normalized")
    assert_eq(normalized.baseRefOid, nil, "empty ref normalized to nil")
    assert_eq(core_pr.author_login(normalized.author), "octocat", "author_login extracts login")

    local candidates = core_pr.base_candidates(normalized, "origin")
    assert_eq(#candidates, 2, "dense base_candidates count")
    assert_eq(candidates[1], "origin/main", "first candidate should be remote/baseRefName")
    assert_eq(candidates[2], "main", "second candidate should be baseRefName")

    local full_candidates = core_pr.base_candidates({
      baseRefOid = "abc123",
      base_ref = "def456",
      baseRefName = "main",
    }, "upstream")
    assert_eq(#full_candidates, 4, "full dense base_candidates count")
    assert_eq(full_candidates[1], "abc123", "baseRefOid first")
    assert_eq(full_candidates[2], "def456", "base_ref second")
    assert_eq(full_candidates[3], "upstream/main", "remote/baseRefName third")
    assert_eq(full_candidates[4], "main", "baseRefName fourth")

    local wt_calc = core_pr.worktree_path("/repos/my repo!", 42, "/cache/wt")
    assert_eq(wt_calc, "/cache/wt/my_repo/pr-42", "worktree_path calculation")
  end)

  run_test("core.diff parses NUL-delimited name-status and numstat for M/A/D/R/binary", function()
    local status_raw = table.concat({
      "M", "hello.lua",
      "A", "src/new_file.lua",
      "D", "to_delete.txt",
      "R100", "old_name.lua", "new_name.lua",
      "M", "logo.png",
      "",
    }, "\0")
    local numstat_raw = table.concat({
      "1\t0\thello.lua",
      "3\t0\tsrc/new_file.lua",
      "0\t1\tto_delete.txt",
      "0\t0\t", "old_name.lua", "new_name.lua",
      "-\t-\tlogo.png",
      "",
    }, "\0")

    local files = core_diff.parse_changed_files(status_raw, numstat_raw, {
      worktree_path = "/wt/pr-42",
      base_ref = "base123",
      head_ref = "head456",
    })
    assert_eq(#files, 5, "parsed changed files count")
    assert_eq(files[1].status, "M", "M status")
    assert_eq(files[1].added, 1, "M added")
    assert_eq(files[1].abs_path, "/wt/pr-42/hello.lua", "M abs_path")
    assert_eq(files[2].status, "A", "A status")
    assert_eq(files[2].added, 3, "A added")
    assert_eq(files[3].status, "D", "D status")
    assert_eq(files[3].removed, 1, "D removed")
    assert_eq(files[4].status, "R", "R status")
    assert_eq(files[4].old_path, "old_name.lua", "R old_path")
    assert_eq(files[4].path, "new_name.lua", "R new_path")
    assert_eq(files[5].binary, true, "binary file flag")
  end)

  run_test("plugin/pr_review.lua registers user commands and public facade exports full API", function()
    vim.cmd.source(vim.fs.joinpath(plugin_root, "plugin", "pr_review.lua"))
    local commands = vim.api.nvim_get_commands({})
    for _, cmd_name in ipairs({
      "PrReview",
      "PrReviewList",
      "PrReviewFiles",
      "PrReviewCleanup",
      "PrReviewToggleReadonly",
      "PrReviewComment",
    }) do
      assert_true(commands[cmd_name] ~= nil, "missing command :" .. cmd_name)
    end
    for _, fn_name in ipairs({
      "setup",
      "get_repos",
      "open",
      "list",
      "files",
      "open_diff",
      "cleanup",
      "toggle_readonly",
      "comment",
      "current",
      "get_current",
    }) do
      assert_true(type(pr_review[fn_name]) == "function", "missing public API function pr_review." .. fn_name)
    end
  end)

  run_test("integrations.gh handles missing gh binary safely", function()
    local out, err = gh.run({ "pr", "list" }, { gh_cmd = "__nonexistent_gh_binary__" })
    assert_eq(out, nil, "stdout should be nil")
    assert_true(type(err) == "string" and err ~= "", "error message expected")
  end)

  run_test("integrations.git.expand_ref fetches simulated PR ref into detached worktree without touching main", function()
    local res, err = git.expand_ref(local_repo, "pull/42/head", {
      number = 42,
      worktree_root = wt_root,
      base_ref = "main",
    })
    assert_true(res ~= nil, "expand_ref failed: " .. tostring(err))
    assert_eq(res.reused, false, "first expansion should create worktree")
    assert_eq(res.head_oid, fixture.head_oid, "head_oid mismatch")
    assert_eq(res.base_oid, fixture.base_oid, "base_oid mismatch")

    local expected_path = git.normalize_path(vim.fs.joinpath(wt_root, "sample-repo", "pr-42"))
    assert_eq(git.path_key(res.worktree_path), git.path_key(expected_path), "worktree path mismatch")
    assert_true(vim.uv.fs_stat(res.worktree_path) ~= nil, "worktree directory missing")
    assert_true(vim.uv.fs_stat(vim.fs.joinpath(res.worktree_path, "src", "new_file.lua")) ~= nil, "added file missing")
    assert_true(vim.uv.fs_stat(vim.fs.joinpath(res.worktree_path, "to_delete.txt")) == nil, "deleted file should not exist")

    -- Verify user's active branch in local_repo was untouched.
    local active_branch = git_must(local_repo, { "rev-parse", "--abbrev-ref", "HEAD" })
    assert_eq(active_branch, "main", "active branch in main repo must stay on main")

    -- Second call should reuse existing worktree.
    local res2, err2 = git.expand_ref(local_repo, "pull/42/head", {
      number = 42,
      worktree_root = wt_root,
      base_ref = "main",
    })
    assert_true(res2 ~= nil, "second expand_ref failed: " .. tostring(err2))
    assert_eq(res2.reused, true, "second expansion should reuse existing worktree")

    expanded_wt_path = res.worktree_path
  end)

  run_test("integrations.git.diff reports M/A/D/R entries with line counts and worktree abs_path", function()
    local files, err = git.diff(local_repo, fixture.base_oid, fixture.head_oid, {
      worktree_path = expanded_wt_path,
    })
    assert_true(files ~= nil, "diff failed: " .. tostring(err))
    assert_eq(#files, 4, "expected 4 changed files")

    local by_path = {}
    for _, f in ipairs(files) do
      by_path[f.path] = f
    end

    local mod = by_path["hello.lua"]
    assert_true(mod ~= nil, "hello.lua missing")
    assert_eq(mod.status, "M", "hello.lua status")
    assert_eq(mod.added, 1, "hello.lua added lines")
    assert_eq(mod.removed, 0, "hello.lua removed lines")
    assert_true(git.path_in_dir(mod.abs_path, expanded_wt_path), "hello.lua abs_path inside worktree")

    local added = by_path["src/new_file.lua"]
    assert_true(added ~= nil, "src/new_file.lua missing")
    assert_eq(added.status, "A", "src/new_file.lua status")
    assert_eq(added.added, 3, "src/new_file.lua added lines")
    assert_eq(added.removed, 0, "src/new_file.lua removed lines")
    assert_true(git.path_in_dir(added.abs_path, expanded_wt_path), "new_file.lua abs_path inside worktree")

    local del = by_path["to_delete.txt"]
    assert_true(del ~= nil, "to_delete.txt missing")
    assert_eq(del.status, "D", "to_delete.txt status")
    assert_eq(del.added, 0, "to_delete.txt added lines")
    assert_eq(del.removed, 1, "to_delete.txt removed lines")

    local ren = by_path["new_name.lua"]
    assert_true(ren ~= nil, "new_name.lua missing")
    assert_eq(ren.status, "R", "new_name.lua status")
    assert_eq(ren.old_path, "old_name.lua", "new_name.lua old_path")
    assert_eq(ren.added, 0, "new_name.lua added lines")
    assert_eq(ren.removed, 0, "new_name.lua removed lines")
    assert_true(git.path_in_dir(ren.abs_path, expanded_wt_path), "new_name.lua abs_path inside worktree")
  end)

  run_test("pr_review.open enforces read-only buffers, opens diffs, and toggles read-only", function()
    pr_review.setup({
      readonly = true,
      worktree_root = wt_root,
      picker = "select",
    })

    local session, err = pr_review.open({
      number = 42,
      title = "Simulated PR #42",
      url = "https://example.invalid/pr/42",
      baseRefName = "main",
      headRefName = "feature/pr-42",
      baseRefOid = fixture.base_oid,
      headRefOid = fixture.head_oid,
    }, local_repo, { open_picker = false })
    assert_true(session ~= nil, "pr_review.open failed: " .. tostring(err))
    assert_eq(session.reused, true, "should reuse existing worktree")
    assert_eq(#session.files, 4, "session changed files count")
    assert_eq(pr_review.current(), session, "pr_review.current() returns active session")

    -- Opening a file inside worktree directly should trigger readonly autocmd.
    local wt_hello = vim.fs.joinpath(session.worktree_path, "hello.lua")
    vim.cmd.edit(vim.fn.fnameescape(wt_hello))
    local direct_buf = vim.api.nvim_get_current_buf()
    assert_eq(vim.bo[direct_buf].readonly, true, "worktree buffer must be readonly")
    assert_eq(vim.bo[direct_buf].modifiable, false, "worktree buffer must not be modifiable")

    -- Map entries by path for diff checks.
    local by_path = {}
    for _, f in ipairs(session.files) do
      by_path[f.path] = f
    end

    -- Open diff for modified file.
    local mod_view, mod_err = pr_review.open_diff(by_path["hello.lua"], session)
    assert_true(mod_view ~= nil, "open_diff modified failed: " .. tostring(mod_err))
    assert_eq(vim.bo[mod_view.left_buf].readonly, true, "left base buffer readonly")
    assert_eq(vim.bo[mod_view.left_buf].modifiable, false, "left base buffer unmodifiable")
    assert_eq(#vim.api.nvim_buf_get_lines(mod_view.left_buf, 0, -1, false), 2, "left base buffer lines")
    assert_eq(vim.bo[mod_view.right_buf].readonly, true, "right worktree buffer readonly")
    assert_eq(vim.bo[mod_view.right_buf].modifiable, false, "right worktree buffer unmodifiable")
    assert_eq(#vim.api.nvim_buf_get_lines(mod_view.right_buf, 0, -1, false), 3, "right worktree buffer lines")
    assert_eq(vim.wo[mod_view.left_win].diff, true, "left window diff mode")
    assert_eq(vim.wo[mod_view.right_win].diff, true, "right window diff mode")

    -- Toggle readonly OFF via user command.
    vim.cmd("PrReviewToggleReadonly")
    assert_eq(session.readonly, false, "session.readonly should be false after toggle")
    assert_eq(vim.bo[mod_view.right_buf].readonly, false, "right buffer should become writable")
    assert_eq(vim.bo[mod_view.right_buf].modifiable, true, "right buffer should become modifiable")
    assert_eq(vim.bo[mod_view.left_buf].readonly, true, "left base buffer must stay readonly")
    assert_eq(vim.bo[mod_view.left_buf].modifiable, false, "left base buffer must stay unmodifiable")

    -- Toggle readonly ON via user command.
    vim.cmd("PrReviewToggleReadonly")
    assert_eq(session.readonly, true, "session.readonly should be true after second toggle")
    assert_eq(vim.bo[mod_view.right_buf].readonly, true, "right buffer readonly restored")
    assert_eq(vim.bo[mod_view.right_buf].modifiable, false, "right buffer unmodifiable restored")

    -- Open diff for added, deleted, and renamed files.
    local add_view, add_err = pr_review.open_diff(by_path["src/new_file.lua"], session)
    assert_true(add_view ~= nil, "open_diff added failed: " .. tostring(add_err))
    assert_eq(vim.bo[add_view.right_buf].readonly, true, "added file right buffer readonly")

    local del_view, del_err = pr_review.open_diff(by_path["to_delete.txt"], session)
    assert_true(del_view ~= nil, "open_diff deleted failed: " .. tostring(del_err))
    assert_eq(vim.bo[del_view.left_buf].readonly, true, "deleted file left buffer readonly")
    assert_eq(vim.bo[del_view.right_buf].readonly, true, "deleted file right buffer readonly")

    local ren_view, ren_err = pr_review.open_diff(by_path["new_name.lua"], session)
    assert_true(ren_view ~= nil, "open_diff renamed failed: " .. tostring(ren_err))
    assert_eq(#vim.api.nvim_buf_get_lines(ren_view.left_buf, 0, -1, false), 2, "renamed left base lines loaded from old_path")
    assert_eq(vim.bo[ren_view.right_buf].readonly, true, "renamed right buffer readonly")
  end)

  run_test("workspace integration uses workspace.get_repos() and falls back to cwd git root", function()
    vim.fn.chdir(local_repo)
    package.loaded["workspace"] = nil
    local fallback_repos = pr_review.get_repos()
    assert_eq(#fallback_repos, 1, "fallback repo count")
    assert_eq(git.path_key(fallback_repos[1].path), git.path_key(local_repo), "fallback repo path")

    package.loaded["workspace"] = {
      get_repos = function()
        return {
          { name = "custom-ws-repo", path = local_repo },
        }
      end,
    }
    local ws_repos = pr_review.get_repos()
    assert_eq(#ws_repos, 1, "workspace repo count")
    assert_eq(ws_repos[1].name, "custom-ws-repo", "workspace repo name")
    assert_eq(git.path_key(ws_repos[1].path), git.path_key(local_repo), "workspace repo path")
    package.loaded["workspace"] = nil
    vim.fn.chdir(orig_cwd)
  end)

  run_test("pr_review.cleanup removes worktree and keeps main repo intact", function()
    local ok, err = pr_review.cleanup()
    assert_true(ok, "cleanup failed: " .. tostring(err))
    assert_eq(pr_review.current(), nil, "current session cleared")
    assert_eq(pr_review.get_current(), nil, "get_current session cleared")
    assert_true(vim.uv.fs_stat(expanded_wt_path) == nil, "worktree directory should be removed")

    local remaining = git.list_worktrees(local_repo) or {}
    assert_eq(#remaining, 1, "only main repository worktree should remain")

    local active_branch = git_must(local_repo, { "rev-parse", "--abbrev-ref", "HEAD" })
    assert_eq(active_branch, "main", "main repo should remain on main")
  end)

  run_test("picker supports integrations.snacks integration and vim.ui.select fallback", function()
    local sample_files = {
      { path = "hello.lua", abs_path = vim.fs.joinpath(local_repo, "hello.lua"), status = "M", added = 1, removed = 0 },
      { path = "to_delete.txt", abs_path = vim.fs.joinpath(local_repo, "to_delete.txt"), status = "D", added = 0, removed = 1 },
    }
    local sample_prs = {
      {
        number = 42,
        title = "Demo PR",
        url = "https://example.invalid/pr/42",
        author = { login = "octocat" },
        headRefName = "feature/pr-42",
        baseRefName = "main",
        repo_name = "sample-repo",
        repo_root = local_repo,
      },
    }

    -- Test vim.ui.select fallback.
    local orig_select = vim.ui.select
    local selected_file = nil
    vim.ui.select = function(items, opts, on_choice)
      assert_true(type(opts.format_item(items[1])) == "string", "format_item should return string")
      on_choice(items[1])
    end
    picker.pick_files(sample_files, { picker = "select" }, function(entry)
      selected_file = entry
    end)
    assert_true(selected_file ~= nil and selected_file.path == "hello.lua", "vim.ui.select file callback failed")

    local selected_pr = nil
    picker.pick_prs(sample_prs, { picker = "select" }, function(entry)
      selected_pr = entry
    end)
    assert_true(selected_pr ~= nil and selected_pr.number == 42, "vim.ui.select pr callback failed")
    vim.ui.select = orig_select

    -- Test Snacks.picker integration.
    local orig_snacks = _G.Snacks
    local snacks_called = 0
    local captured_opts = {}
    _G.Snacks = {
      picker = {
        pick = function(opts)
          snacks_called = snacks_called + 1
          table.insert(captured_opts, opts)
          assert_true(#opts.items >= 1, "snacks items count")
          local formatted = opts.format(opts.items[1])
          assert_true(type(formatted) == "table" and #formatted > 0, "snacks format output")
          opts.confirm({ close = function() end }, opts.items[1])
        end,
      },
    }
    local snacks_file = nil
    picker.pick_files(sample_files, { picker = "auto" }, function(entry)
      snacks_file = entry
    end)
    assert_eq(snacks_file, nil, "snacks file callback should be deferred via vim.schedule")
    assert_true(vim.wait(1000, function()
      return snacks_file ~= nil
    end), "snacks file scheduled callback timed out")
    assert_true(snacks_file.path == "hello.lua", "snacks file callback failed")

    local file_opts = captured_opts[1]
    assert_true(type(file_opts.preview) == "function", "pick_files should pass a custom preview function")
    assert_eq(#file_opts.items, 2, "snacks file items count")
    assert_eq(file_opts.items[1].file, sample_files[1].abs_path, "non-deleted item should set file")
    assert_eq(file_opts.items[1].preview, nil, "non-deleted item should not set mismatched string preview")
    assert_eq(file_opts.items[2].file, nil, "deleted item should not set file")
    assert_true(
      type(file_opts.items[2].preview) == "table" and type(file_opts.items[2].preview.text) == "string",
      "deleted item should set table preview"
    )

    local preview_file_called = false
    file_opts.preview({
      item = file_opts.items[1],
      preview = {
        file = function()
          preview_file_called = true
        end,
      },
    })
    assert_true(preview_file_called, "custom preview calls ctx.preview:file() for existing files")

    local deleted_preview_lines = nil
    file_opts.preview({
      item = file_opts.items[2],
      preview = {
        reset = function() end,
        set_lines = function(_, lines)
          deleted_preview_lines = lines
        end,
        highlight = function() end,
      },
    })
    assert_true(
      deleted_preview_lines ~= nil and deleted_preview_lines[1]:find("Deleted file: to_delete.txt", 1, true) ~= nil,
      "custom preview renders deleted file message"
    )

    local snacks_pr = nil
    picker.pick_prs(sample_prs, { picker = "auto" }, function(entry)
      snacks_pr = entry
    end)
    assert_eq(snacks_pr, nil, "snacks pr callback should be deferred via vim.schedule")
    assert_true(vim.wait(1000, function()
      return snacks_pr ~= nil
    end), "snacks pr scheduled callback timed out")
    assert_true(snacks_pr.number == 42, "snacks pr callback failed")

    local pr_opts = captured_opts[2]
    assert_eq(pr_opts.preview, "preview", "pick_prs should pass preview = 'preview'")
    assert_eq(#pr_opts.items, 1, "snacks pr items count")
    assert_eq(pr_opts.items[1].file, nil, "pr item should not require file")
    assert_true(
      type(pr_opts.items[1].preview) == "table" and pr_opts.items[1].preview.ft == "markdown",
      "pr item should set markdown preview"
    )

    assert_eq(snacks_called, 2, "Snacks.picker.pick should be invoked twice")
    _G.Snacks = orig_snacks
  end)

  run_test("pr_review.list runs gh.list_prs_async in parallel interactively and supports sync mode", function()
    local saved_ws = package.loaded["workspace"]
    local saved_list_async = gh.list_prs_async
    local saved_list_sync = gh.list_prs
    local saved_select = vim.ui.select

    -- Provide two distinct git repos via a temp sub-repo since get_repos deduplicates paths
    local second_repo = vim.fs.joinpath(tmp_root, "second-repo")
    vim.fn.mkdir(second_repo, "p")
    git_must(second_repo, { "init" })
    package.loaded["workspace"] = {
      get_repos = function()
        return {
          { name = "repo-a", path = local_repo },
          { name = "repo-b", path = second_repo },
        }
      end,
    }

    local pending = {}
    gh.list_prs_async = function(repo_root, _opts, cb)
      table.insert(pending, { repo_root = repo_root, cb = cb })
    end

    local picked_items = nil
    vim.ui.select = function(items, _opts, _cb)
      picked_items = items
    end

    pr_review.setup({ picker = "select" })
    local ret = pr_review.list()
    assert_eq(ret, nil, "interactive async list returns nil while pending")
    assert_eq(#pending, 2, "both repos launched concurrently via list_prs_async")
    assert_eq(picked_items, nil, "picker waits until all repos settle")

    -- Settle second repo first, then first repo -> order should still preserve repo order
    pending[2].cb({ { number = 2, title = "PR B" } }, nil)
    assert_eq(picked_items, nil, "picker still waiting for first repo")
    pending[1].cb({ { number = 1, title = "PR A" } }, nil)
    assert_true(picked_items ~= nil and #picked_items == 2, "picker opened with combined PRs")
    assert_eq(picked_items[1].number, 1, "repo-a PR preserved first")
    assert_eq(picked_items[2].number, 2, "repo-b PR preserved second")

    -- Programmatic sync mode returns PRs synchronously
    local sync_calls = 0
    gh.list_prs = function(o)
      sync_calls = sync_calls + 1
      return { { number = sync_calls, title = "Sync " .. tostring(o.cwd) } }, nil
    end
    local sync_prs = pr_review.list({ sync = true, open_picker = false })
    assert_eq(#sync_prs, 2, "sync list returns combined PRs synchronously")
    assert_eq(sync_calls, 2, "sync list queried both repos")

    gh.list_prs_async = saved_list_async
    gh.list_prs = saved_list_sync
    vim.ui.select = saved_select
    package.loaded["workspace"] = saved_ws
  end)

  run_test("readonly autocmd skips non-empty buftype and URI buffer names before normalizing path", function()
    local saved_normalize = git.normalize_path
    local normalize_calls = 0
    git.normalize_path = function(p)
      normalize_calls = normalize_calls + 1
      return saved_normalize(p)
    end

    -- Ensure an active worktree exists so the autocmd proceeds past the empty-worktrees guard
    core_pr.set_session(core_pr.new_session({
      repo_root = local_repo,
      repo_name = "sample-repo",
      worktree_path = vim.fs.joinpath(wt_root, "dummy-wt"),
      pr = { number = 1, title = "t" },
      base_ref = "main",
      head_ref = "HEAD",
      files = {},
      readonly = true,
    }))

    local scratch_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[scratch_buf].buftype = "nofile"
    vim.api.nvim_buf_set_name(scratch_buf, "pr-review://base/abc/file.lua")
    vim.api.nvim_exec_autocmds("BufEnter", { buffer = scratch_buf, modeline = false })
    assert_eq(normalize_calls, 0, "nofile buffer skipped before normalize_path")

    local uri_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[uri_buf].buftype = ""
    vim.api.nvim_buf_set_name(uri_buf, "fugitive://repo/.git//0/file.lua")
    vim.api.nvim_exec_autocmds("BufEnter", { buffer = uri_buf, modeline = false })
    assert_eq(normalize_calls, 0, "URI buffer skipped before normalize_path")

    pcall(vim.api.nvim_buf_delete, scratch_buf, { force = true })
    pcall(vim.api.nvim_buf_delete, uri_buf, { force = true })
    core_pr.reset_state()
    git.normalize_path = saved_normalize
  end)

  run_test("integrations.git.expand supports local commit mode, baseRefName fallback, and direct cleanup", function()
    local res, err = git.expand(local_repo, {
      number = 99,
      commit = fixture.head_oid,
      baseRefName = "main",
    }, {
      worktree_root = wt_root,
      local_only = true,
    })
    assert_true(res ~= nil, "local expand failed: " .. tostring(err))
    assert_eq(res.base_oid, fixture.base_oid, "base_oid should resolve from baseRefName when baseRefOid/base_ref are nil")
    assert_true(vim.uv.fs_stat(res.worktree_path) ~= nil, "local worktree missing")

    local ok, clean_err = git.cleanup(res.worktree_path)
    assert_true(ok, "direct git.cleanup failed: " .. tostring(clean_err))
    assert_true(vim.uv.fs_stat(res.worktree_path) == nil, "local worktree not removed")
  end)
end)

teardown_fixture()

if not ok_suite then
  io.stderr:write("SUITE ERROR: " .. tostring(suite_err) .. "\n")
  vim.cmd("cq 1")
end

io.write(string.format("\nSummary: %d passed, %d failed\n", passed, failed))
if failed > 0 then
  vim.cmd("cq 1")
end
vim.cmd("qa!")
