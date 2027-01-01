-- End-to-end and unit headless test suite for ai-review.nvim
-- Run with: nvim --headless -u NONE -l tests/run.lua

local script_path = debug.getinfo(1, "S").source:sub(2)
local plugin_root = vim.fs.normalize(vim.fs.dirname(vim.fs.dirname(script_path)))
vim.opt.rtp:prepend(plugin_root)

local ai_review = require("ai_review")
local core_snapshot = require("ai_review.core.snapshot")
local core_changes = require("ai_review.core.changes")
local core_undo = require("ai_review.core.undo")
local git = require("ai_review.integrations.git")
local fs = require("ai_review.fs")
local ui_diff = require("ai_review.diff")

local passed = 0
local failed = 0

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s: expected %s, got %s", msg or "assert_eq", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg or "assert_true failed", 2)
  end
end

local function run_test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("PASS: " .. name)
  else
    failed = failed + 1
    print("FAIL: " .. name .. "\n  " .. tostring(err))
  end
end

local function write_file(path, content)
  local ok, err = fs.write_file_bytes(path, content)
  assert_true(ok, "write_file failed for " .. path .. ": " .. tostring(err))
end

local function read_file(path)
  local bytes, err = fs.read_file_bytes(path)
  assert_true(bytes ~= nil, "read_file failed for " .. path .. ": " .. tostring(err))
  return bytes
end

local function init_git_repo(dir)
  vim.fn.mkdir(dir, "p")
  local r1 = git.run(dir, { "init" }, { text = true })
  assert_true(r1.ok, "git init failed: " .. r1.stderr)
  git.run(dir, { "config", "core.autocrlf", "false" }, { text = true })
  git.run(dir, { "config", "user.name", "Test User" }, { text = true })
  git.run(dir, { "config", "user.email", "test@example.com" }, { text = true })
end

local function commit_all(dir, msg)
  local a = git.run(dir, { "add", "." }, { text = true })
  assert_true(a.ok, "git add failed: " .. a.stderr)
  local c = git.run(dir, { "commit", "-m", msg }, { text = true })
  assert_true(c.ok, "git commit failed: " .. c.stderr)
end

local function git_status_porcelain(dir)
  local res = git.run(dir, { "status", "--porcelain" }, { text = true })
  assert_true(res.ok, "git status failed: " .. res.stderr)
  return res.stdout
end

local function index_hash(dir)
  local gd = git.get_git_dir(dir)
  local bytes = read_file(gd .. "/index")
  return vim.fn.sha256(bytes)
end

local function list_leftover_temp_indexes(dir)
  local gd = git.get_git_dir(dir)
  local leftovers = {}
  local handle = vim.uv.fs_scandir(gd)
  if handle then
    while true do
      local name = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      if vim.startswith(name, "ai-review-") then
        leftovers[#leftovers + 1] = name
      end
    end
  end
  return leftovers
end

local function resolve_bash_cmd()
  if vim.fn.has("win32") ~= 1 then
    local bash = vim.fn.exepath("bash")
    return bash ~= "" and bash or "bash", nil
  end

  local candidates = {}
  local git_exe = vim.fn.exepath("git")
  if git_exe ~= "" then
    local git_root = vim.fs.dirname(vim.fs.dirname(git_exe))
    candidates[#candidates + 1] = vim.fs.joinpath(git_root, "bin", "bash.exe")
    candidates[#candidates + 1] = vim.fs.joinpath(git_root, "usr", "bin", "bash.exe")
  end
  candidates[#candidates + 1] = "C:/Program Files/Git/bin/bash.exe"
  candidates[#candidates + 1] = "C:/Program Files/Git/usr/bin/bash.exe"

  for _, candidate in ipairs(candidates) do
    if vim.fn.executable(candidate) == 1 then
      return candidate, nil
    end
  end

  local fallback = vim.fn.exepath("bash")
  if fallback ~= "" then
    local norm = git.normalize_path(fallback):lower()
    if norm:find("/windows/system32/bash%.exe$") or norm:find("/windows/sysnative/bash%.exe$") then
      return nil, "Git Bash not found (bash resolves to WSL System32\\bash.exe)"
    end
    return fallback, nil
  end

  return nil, "bash executable not found on Windows"
end

-- Create isolated temp directory
local tmp_root = git.normalize_path(vim.fn.tempname() .. "_ai_review_test")
local repo1 = tmp_root .. "/repo1"
local repo2 = tmp_root .. "/repo2"

local function cleanup()
  pcall(vim.fn.delete, tmp_root, "rf")
end

local suite_ok, suite_err = pcall(function()
  run_test("core layer has no dependency on ui, nvim, adapters, or vim", function()
    local core_files = {
      plugin_root .. "/lua/ai_review/core/snapshot.lua",
      plugin_root .. "/lua/ai_review/core/changes.lua",
      plugin_root .. "/lua/ai_review/core/undo.lua",
    }
    for _, fpath in ipairs(core_files) do
      local src = read_file(fpath)
      assert_eq(src:find("ai_review%.diff", 1), nil, fpath .. " must not depend on ui")
      assert_eq(src:find("ai_review%.fs", 1), nil, fpath .. " must not depend on nvim")
      assert_eq(src:find("ai_review%.integrations", 1), nil, fpath .. " must not depend on adapters")
      assert_eq(src:find('require%(', 1), nil, fpath .. " should have zero require() calls")
      assert_eq(src:find("%f[%w_]vim%f[^%w_]", 1), nil, fpath .. " must not reference vim")
    end
  end)

  run_test("core pure logic: snapshot, changes, and undo plan calculation", function()
    -- core.snapshot
    local id = core_snapshot.generate_id({ timestamp = "20260102-030405", entropy = 42 })
    assert_true(core_snapshot.is_valid_id(id), "generated snapshot id valid: " .. id)
    local ref = core_snapshot.make_ref(id)
    assert_eq(ref, core_snapshot.REF_PREFIX .. id, "make_ref")
    assert_eq(core_snapshot.parse_ref(ref), id, "parse_ref")
    assert_eq(core_snapshot.parse_ref("HEAD"), nil, "parse_ref ignores HEAD")
    assert_eq(core_snapshot.resolve_active_base({ selected_base = "HEAD" }), "HEAD", "resolve HEAD")
    assert_eq(
      core_snapshot.resolve_active_base({
        latest_refs = { { sym_target = ref, sym_exists = true } },
      }),
      ref,
      "resolve symbolic latest ref"
    )
    local older_ref = core_snapshot.make_ref("20260101-010101-0001")
    local newer_ref = core_snapshot.make_ref("20260103-010101-ffff")
    assert_eq(
      core_snapshot.resolve_active_base({
        latest_refs = {
          { sym_target = older_ref, sym_exists = true },
          { sym_target = newer_ref, sym_exists = true },
        },
      }),
      newer_ref,
      "resolve newest symbolic latest ref across repos"
    )
    local r_ref, r_oid = core_snapshot.resolve_repo_base_ref(ref, nil, "deadbeef")
    assert_eq(r_ref, "HEAD", "fallback to HEAD when target oid missing")
    assert_eq(r_oid, "deadbeef", "fallback HEAD oid")

    -- core.changes
    local ns_raw = "A\0new.lua\0M\0mod.lua\0D\0old.lua\0"
    local num_raw = "3\t0\tnew.lua\0" .. "2\t1\tmod.lua\0" .. "0\t5\told.lua\0"
    local items = core_changes.build_repo_changes({ name = "r", root = "/tmp/r" }, ns_raw, num_raw, "HEAD")
    assert_eq(#items, 3, "parsed 3 changes")
    assert_eq(items[1].status, "A", "item 1 status A")
    assert_eq(items[1].abs_path, "/tmp/r/new.lua", "item 1 abs_path")
    assert_eq(items[2].added, 2, "item 2 added")
    assert_eq(items[2].removed, 1, "item 2 removed")
    assert_eq(items[3].status, "D", "item 3 status D")

    -- core.undo
    local plan = core_undo.plan_changes(items)
    assert_eq(#plan.steps, 3, "3 undo steps")
    assert_eq(#plan.invalid, 0, "0 invalid undo steps")
    assert_eq(plan.unlink_count, 1, "1 unlink step for A")
    assert_eq(plan.restore_count, 2, "2 restore steps for M/D")
    assert_eq(plan.steps[1].action, "unlink", "step 1 unlink")
    assert_eq(plan.steps[2].action, "restore", "step 2 restore")
    assert_eq(plan.steps[3].action, "restore", "step 3 restore")
  end)

  -- Setup 2 temporary git repos with initial commits
  init_git_repo(repo1)
  write_file(repo1 .. "/keep.txt", "unchanged line\n")
  write_file(repo1 .. "/modify.txt", "line1\nline2\nline3\n")
  write_file(repo1 .. "/delete.txt", "goodbye\nworld\n")
  commit_all(repo1, "initial repo1")

  init_git_repo(repo2)
  write_file(repo2 .. "/app.lua", "return { version = 1 }\n")
  commit_all(repo2, "initial repo2")

  -- Mock workspace.nvim returning both repos
  package.loaded["workspace"] = {
    get_repos = function()
      return {
        { name = "repo1", path = repo1 },
        { name = "repo2", path = repo2 },
      }
    end,
  }

  ai_review.setup({ auto_refresh = true, diff_layout = "tab" })

  run_test("workspace.get_repos integration", function()
    local repos = ai_review.get_repos()
    assert_eq(#repos, 2, "repo count")
    assert_eq(repos[1].name, "repo1", "repo1 name")
    assert_eq(repos[2].name, "repo2", "repo2 name")
  end)

  local snap1
  run_test("shadow snapshot creation does not touch git index or status", function()
    local idx1_before = index_hash(repo1)
    local idx2_before = index_hash(repo2)
    local st1_before = git_status_porcelain(repo1)
    local st2_before = git_status_porcelain(repo2)

    snap1 = ai_review.create_snapshot("before-ai")
    assert_true(snap1.id:match("^%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-%x%x%x%x$") ~= nil, "snapshot id format: " .. snap1.id)
    assert_true(snap1.repos[repo1].ok, "repo1 snapshot ok")
    assert_true(snap1.repos[repo2].ok, "repo2 snapshot ok")

    -- Verify real git index and status are completely untouched
    assert_eq(index_hash(repo1), idx1_before, "repo1 real index unchanged")
    assert_eq(index_hash(repo2), idx2_before, "repo2 real index unchanged")
    assert_eq(git_status_porcelain(repo1), st1_before, "repo1 status unchanged")
    assert_eq(git_status_porcelain(repo2), st2_before, "repo2 status unchanged")

    -- Verify unique temp index naming and cleanup
    local name1 = git.make_temp_index_name("ai-review-index")
    local name2 = git.make_temp_index_name("ai-review-index")
    assert_true(name1:match("^ai%-review%-index%-%d+%-%d+$") ~= nil, "temp index name format: " .. name1)
    assert_true(name1 ~= name2, "consecutive temp index names are unique")
    assert_eq(#list_leftover_temp_indexes(repo1), 0, "no temp index files leaked in repo1")
    assert_eq(#list_leftover_temp_indexes(repo2), 0, "no temp index files leaked in repo2")

    -- Verify list_snapshots() and get_base()
    local list = ai_review.list_snapshots()
    assert_eq(#list, 1, "snapshot list count")
    assert_eq(list[1].id, snap1.id, "listed snapshot id")
    assert_eq(list[1].label, "before-ai", "listed snapshot label")
    assert_eq(list[1].repo_count, 2, "shared snapshot spans 2 repos")
    assert_eq(ai_review.get_base(), core_snapshot.REF_PREFIX .. snap1.id, "default base is latest snapshot")
  end)

  local function apply_ai_edits()
    -- Modify repo1/modify.txt: replace line2 -> line2_edited + add line4 (+2, -1)
    write_file(repo1 .. "/modify.txt", "line1\nline2_edited\nline3\nline4\n")
    -- Delete repo1/delete.txt (-2 lines)
    assert_true(vim.uv.fs_unlink(repo1 .. "/delete.txt"), "unlink delete.txt")
    -- Add new untracked file in repo2 (+3 lines)
    write_file(repo2 .. "/new_file.lua", "local x = 1\nlocal y = 2\nreturn x + y\n")
  end

  local function find_change(changes, rname, rel_path)
    for _, c in ipairs(changes) do
      if c.repo_name == rname and c.path == rel_path then
        return c
      end
    end
    return nil
  end

  run_test("get_changes detects M, D, and untracked A with exact counts without touching real index", function()
    apply_ai_edits()
    local idx1_before = index_hash(repo1)
    local idx2_before = index_hash(repo2)

    local changes = ai_review.get_changes()
    assert_eq(#changes, 3, "total detected changes")

    local c_mod = find_change(changes, "repo1", "modify.txt")
    assert_true(c_mod ~= nil, "found modify.txt")
    assert_eq(c_mod.status, "M", "modify.txt status")
    assert_eq(c_mod.added, 2, "modify.txt added lines")
    assert_eq(c_mod.removed, 1, "modify.txt removed lines")
    assert_eq(c_mod.reviewed, false, "modify.txt reviewed false")

    local c_del = find_change(changes, "repo1", "delete.txt")
    assert_true(c_del ~= nil, "found delete.txt")
    assert_eq(c_del.status, "D", "delete.txt status")
    assert_eq(c_del.added, 0, "delete.txt added lines")
    assert_eq(c_del.removed, 2, "delete.txt removed lines")

    local c_add = find_change(changes, "repo2", "new_file.lua")
    assert_true(c_add ~= nil, "found new_file.lua")
    assert_eq(c_add.status, "A", "new_file.lua status")
    assert_eq(c_add.added, 3, "new_file.lua added lines")
    assert_eq(c_add.removed, 0, "new_file.lua removed lines")

    -- Real git indexes must remain untouched; new_file.lua must stay untracked (??)
    assert_eq(index_hash(repo1), idx1_before, "repo1 index untouched after get_changes")
    assert_eq(index_hash(repo2), idx2_before, "repo2 index untouched after get_changes")
    assert_eq(#list_leftover_temp_indexes(repo1), 0, "no temp diff index files leaked in repo1")
    assert_eq(#list_leftover_temp_indexes(repo2), 0, "no temp diff index files leaked in repo2")
    local st2 = git_status_porcelain(repo2)
    assert_true(st2:find("%?%? new_file%.lua") ~= nil, "new_file.lua remains untracked in git status: " .. st2)
  end)

  run_test("toggle_reviewed persists per content hash and auto-clears on content change", function()
    local changes = ai_review.get_changes()
    local c_mod = find_change(changes, "repo1", "modify.txt")
    assert_eq(c_mod.reviewed, false, "initially unreviewed")

    local state1 = ai_review.toggle_reviewed(c_mod)
    assert_eq(state1, true, "toggled to reviewed")
    local c_mod2 = find_change(ai_review.get_changes(), "repo1", "modify.txt")
    assert_eq(c_mod2.reviewed, true, "persists across get_changes")

    -- Modify file content -> reviewed must auto-clear
    write_file(repo1 .. "/modify.txt", "line1\nline2_changed_again\nline3\nline4\n")
    local c_mod3 = find_change(ai_review.get_changes(), "repo1", "modify.txt")
    assert_eq(c_mod3.reviewed, false, "auto-cleared after file content changed")

    -- Toggle back on and test clear_reviewed()
    ai_review.toggle_reviewed(c_mod3)
    assert_eq(find_change(ai_review.get_changes(), "repo1", "modify.txt").reviewed, true, "re-marked reviewed")
    ai_review.clear_reviewed()
    assert_eq(find_change(ai_review.get_changes(), "repo1", "modify.txt").reviewed, false, "cleared by clear_reviewed")

    -- Restore exact edit state for subsequent tests
    write_file(repo1 .. "/modify.txt", "line1\nline2_edited\nline3\nline4\n")
  end)

  run_test("open_diff opens readonly left scratch and editable right real buffer in diff mode", function()
    local c_mod = find_change(ai_review.get_changes(), "repo1", "modify.txt")
    local opened = ai_review.open_diff(c_mod)

    assert_true(vim.api.nvim_buf_is_valid(opened.left_buf), "left_buf valid")
    assert_true(vim.api.nvim_buf_is_valid(opened.right_buf), "right_buf valid")
    assert_eq(vim.bo[opened.left_buf].modifiable, false, "left_buf nomodifiable")
    assert_eq(vim.bo[opened.left_buf].readonly, true, "left_buf readonly")
    assert_eq(vim.bo[opened.left_buf].buftype, "nofile", "left_buf scratch")
    local left_lines = vim.api.nvim_buf_get_lines(opened.left_buf, 0, -1, false)
    assert_eq(table.concat(left_lines, "\n"), "line1\nline2\nline3", "left_buf has base content")

    assert_eq(vim.bo[opened.right_buf].modifiable, true, "right_buf editable")
    assert_eq(vim.bo[opened.right_buf].buftype, "", "right_buf real file buffer")
    assert_eq(vim.wo[opened.left_win].diff, true, "left_win diff mode enabled")
    assert_eq(vim.wo[opened.right_win].diff, true, "right_win diff mode enabled")
    assert_eq(vim.api.nvim_get_current_win(), opened.right_win, "right_win focused")

    -- Unified diff preview helper check
    local udiff = ui_diff.get_unified_diff(c_mod)
    assert_true(#udiff >= 3, "unified diff has lines")

    vim.cmd("tabclose!")
  end)

  run_test("undo_file restores A (deletes untracked), M (exact content), and D (recreates file)", function()
    local changes = ai_review.get_changes()
    local c_add = find_change(changes, "repo2", "new_file.lua")
    local c_mod = find_change(changes, "repo1", "modify.txt")
    local c_del = find_change(changes, "repo1", "delete.txt")

    -- Undo A: deletes newly created untracked file
    local ok_a, err_a = ai_review.undo_file(c_add)
    assert_true(ok_a, "undo A ok: " .. tostring(err_a))
    assert_eq(vim.uv.fs_stat(repo2 .. "/new_file.lua"), nil, "new_file.lua deleted from disk")

    -- Undo M: restores exact original content
    local ok_m, err_m = ai_review.undo_file(c_mod)
    assert_true(ok_m, "undo M ok: " .. tostring(err_m))
    assert_eq(read_file(repo1 .. "/modify.txt"), "line1\nline2\nline3\n", "modify.txt exact content restored")

    -- Undo D: recreates deleted file with exact original content
    local ok_d, err_d = ai_review.undo_file(c_del)
    assert_true(ok_d, "undo D ok: " .. tostring(err_d))
    assert_eq(read_file(repo1 .. "/delete.txt"), "goodbye\nworld\n", "delete.txt exact content restored")

    assert_eq(#ai_review.get_changes(), 0, "no changes remain after undo_file")
    assert_eq(git_status_porcelain(repo1), "", "repo1 git status clean")
    assert_eq(git_status_porcelain(repo2), "", "repo2 git status clean")
  end)

  run_test("undo_all({ force = true }) restores all changes across all repos", function()
    apply_ai_edits()
    assert_eq(#ai_review.get_changes(), 3, "3 changes before undo_all")

    local ok, count, errs = ai_review.undo_all({ force = true })
    assert_true(ok, "undo_all ok: " .. vim.inspect(errs))
    assert_eq(count, 3, "undo_all restored 3 files")
    assert_eq(#ai_review.get_changes(), 0, "0 changes after undo_all")
    assert_eq(vim.uv.fs_stat(repo2 .. "/new_file.lua"), nil, "untracked file deleted by undo_all")
    assert_eq(read_file(repo1 .. "/modify.txt"), "line1\nline2\nline3\n", "modify.txt restored by undo_all")
    assert_eq(read_file(repo1 .. "/delete.txt"), "goodbye\nworld\n", "delete.txt restored by undo_all")
  end)

  run_test("set_base('HEAD') and WorkspaceChanged autocmd", function()
    ai_review.set_base("HEAD")
    assert_eq(ai_review.get_base(), "HEAD", "base set to HEAD")

    local updated_fired = false
    vim.api.nvim_create_autocmd("User", {
      pattern = "AiReviewUpdated",
      once = true,
      callback = function()
        updated_fired = true
      end,
    })

    vim.api.nvim_exec_autocmds("User", { pattern = "WorkspaceChanged", modeline = false })
    assert_true(updated_fired, "AiReviewUpdated fired on WorkspaceChanged")
    assert_eq(ai_review.get_base(), core_snapshot.REF_PREFIX .. snap1.id, "WorkspaceChanged resets base to auto latest")
  end)

  run_test("fallback to cwd git root when workspace module is absent", function()
    local saved_ws = package.loaded["workspace"]
    package.loaded["workspace"] = nil
    local old_cwd = vim.uv.cwd()
    vim.uv.chdir(repo1)

    local repos = ai_review.get_repos()
    assert_eq(#repos, 1, "fallback finds 1 repo")
    assert_eq(repos[1].root, repo1, "fallback root is repo1")

    vim.uv.chdir(old_cwd)
    package.loaded["workspace"] = saved_ws
  end)

  run_test("plugin/ai_review.lua registers all expected user commands", function()
    vim.cmd("runtime plugin/ai_review.lua")
    local cmds = vim.api.nvim_get_commands({})
    local expected = {
      "AiReview",
      "AiReviewSnapshot",
      "AiReviewSnapshots",
      "AiReviewBaseHead",
      "AiReviewUndoFile",
      "AiReviewUndoAll",
      "AiReviewToggleReviewed",
    }
    for _, name in ipairs(expected) do
      assert_true(cmds[name] ~= nil, "missing user command: " .. name)
    end
  end)

  run_test("get_base_info respects opts.base and get_base chooses newest snapshot across repos", function()
    local head_info = ai_review.get_base_info({ base = "HEAD" })
    assert_eq(head_info.ref, "HEAD", "get_base_info respects explicit HEAD")
    assert_eq(head_info.label, "HEAD", "get_base_info label for HEAD")

    local snap_info = ai_review.get_base_info({ base = snap1.id })
    assert_eq(snap_info.ref, core_snapshot.REF_PREFIX .. snap1.id, "get_base_info respects explicit snapshot id")
    assert_eq(snap_info.label, "before-ai", "get_base_info resolves snapshot label")

    -- Create a newer snapshot in repo2 only; get_base() in auto mode should pick the newer snapshot
    local newer_id = "20991231-235959-ffff"
    ai_review.create_snapshot("repo2-newer", { repos = { { name = "repo2", root = repo2 } }, id = newer_id })
    ai_review.set_base(nil)
    assert_eq(ai_review.get_base(), core_snapshot.REF_PREFIX .. newer_id, "get_base selects newest latest ref across repos")

    -- Restore base back to snap1 for subsequent tests
    ai_review.set_base(snap1.id)
  end)

  run_test("open_diff handles status A and status D cleanly without leaking initial unnamed buffer", function()
    apply_ai_edits()
    local function count_unnamed_normal_bufs()
      local count = 0
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_get_name(b) == "" and vim.bo[b].buftype == "" then
          count = count + 1
        end
      end
      return count
    end

    local before_unnamed = count_unnamed_normal_bufs()
    local c_add = find_change(ai_review.get_changes(), "repo2", "new_file.lua")
    local opened = ai_review.open_diff(c_add)
    assert_eq(count_unnamed_normal_bufs(), before_unnamed, "open_diff should not leak initial unnamed buffer")
    assert_eq(vim.bo[opened.left_buf].modifiable, false, "left_buf nomodifiable for A")
    assert_eq(vim.bo[opened.left_buf].readonly, true, "left_buf readonly for A")
    local left_lines = vim.api.nvim_buf_get_lines(opened.left_buf, 0, -1, false)
    assert_eq(table.concat(left_lines, "\n"), "", "left_buf empty for A")
    assert_eq(vim.bo[opened.right_buf].modifiable, true, "right_buf editable for A")
    assert_eq(vim.wo[opened.left_win].diff, true, "left_win diff for A")
    assert_eq(vim.wo[opened.right_win].diff, true, "right_win diff for A")

    local udiff = ui_diff.get_unified_diff(c_add)
    assert_true(table.concat(udiff, "\n"):find("%+local x = 1") ~= nil, "unified diff contains added line")

    vim.cmd("tabclose!")

    local c_del = find_change(ai_review.get_changes(), "repo1", "delete.txt")
    local opened_del = ai_review.open_diff(c_del)
    assert_eq(count_unnamed_normal_bufs(), before_unnamed, "open_diff for D should not leak initial unnamed buffer")
    assert_eq(vim.bo[opened_del.left_buf].readonly, true, "left_buf readonly for D")
    assert_eq(table.concat(vim.api.nvim_buf_get_lines(opened_del.left_buf, 0, -1, false), "\n"), "goodbye\nworld", "left_buf has deleted base content")
    assert_eq(vim.bo[opened_del.right_buf].buftype, "nofile", "right_buf scratch for D")
    assert_eq(vim.bo[opened_del.right_buf].readonly, true, "right_buf readonly for D")
    assert_eq(vim.bo[opened_del.right_buf].modifiable, false, "right_buf nomodifiable for D")
    assert_eq(table.concat(vim.api.nvim_buf_get_lines(opened_del.right_buf, 0, -1, false), "\n"), "", "right_buf empty for D")
    assert_eq(vim.wo[opened_del.left_win].diff, true, "left_win diff for D")
    assert_eq(vim.wo[opened_del.right_win].diff, true, "right_win diff for D")

    vim.cmd("tabclose!")
  end)

  run_test("picker integrates with Snacks.picker, wires picker_keys, respects opts.base, and falls back to vim.ui.select", function()
    -- Test Snacks.picker path with mock
    local captured_opts = nil
    _G.Snacks = {
      picker = {
        pick = function(opts)
          captured_opts = opts
        end,
      },
    }

    -- Default setup has empty picker_keys (no hardcoded u/<M-u>/r/<M-r>)
    ai_review.open()
    assert_true(captured_opts ~= nil, "Snacks.picker.pick called")
    assert_eq(next(captured_opts.win.input.keys), nil, "default input keys are empty")
    assert_eq(next(captured_opts.win.list.keys), nil, "default list keys are empty")

    -- Verify opts.base flows into picker title
    ai_review.open({ base = "HEAD" })
    assert_eq(captured_opts.title, "AI Review (HEAD)", "picker title respects opts.base")

    -- Verify setup({ picker_keys = ... }) wires keys into Snacks.picker
    ai_review.setup({
      picker_keys = {
        input = {
          ["u"] = { "undo_file", mode = { "n" }, desc = "Undo file" },
          ["<M-u>"] = { "undo_file", mode = { "n", "i" }, desc = "Undo file" },
          ["r"] = { "toggle_reviewed", mode = { "n" }, desc = "Toggle reviewed" },
          ["<M-r>"] = { "toggle_reviewed", mode = { "n", "i" }, desc = "Toggle reviewed" },
        },
        list = {
          ["u"] = { "undo_file", desc = "Undo file" },
          ["<M-u>"] = { "undo_file", desc = "Undo file" },
          ["r"] = { "toggle_reviewed", desc = "Toggle reviewed" },
          ["<M-r>"] = { "toggle_reviewed", desc = "Toggle reviewed" },
        },
      },
    })

    ai_review.open()
    assert_true(captured_opts ~= nil, "Snacks.picker.pick called with picker_keys")
    local items = captured_opts.finder()
    assert_eq(#items, 3, "picker finder returned 3 items")
    local formatted = captured_opts.format(items[1])
    assert_true(#formatted >= 5, "picker format returned highlight chunks")

    local preview_lines = nil
    captured_opts.preview({
      item = items[1],
      preview = {
        reset = function() end,
        set_title = function() end,
        set_lines = function(_, lines)
          preview_lines = lines
        end,
        highlight = function() end,
      },
    })
    assert_true(
      vim.wait(2000, function()
        return preview_lines ~= nil
      end),
      "picker preview rendered diff lines"
    )
    assert_true(#preview_lines >= 2, "picker preview rendered diff lines")

    -- Verify configured keybindings wired from setup({ picker_keys = ... })
    local input_keys = captured_opts.win.input.keys
    local list_keys = captured_opts.win.list.keys
    assert_eq(input_keys["<C-u>"], nil, "no <C-u> binding in input")
    assert_eq(input_keys["<C-r>"], nil, "no <C-r> binding in input")
    assert_eq(input_keys["u"][1], "undo_file", "u bound to undo_file in input")
    assert_eq(table.concat(input_keys["u"].mode, ","), "n", "u is normal-mode only in input")
    assert_eq(input_keys["<M-u>"][1], "undo_file", "<M-u> bound to undo_file in input")
    assert_eq(table.concat(input_keys["<M-u>"].mode, ","), "n,i", "<M-u> bound in n/i")
    assert_eq(input_keys["r"][1], "toggle_reviewed", "r bound to toggle_reviewed in input")
    assert_eq(table.concat(input_keys["r"].mode, ","), "n", "r is normal-mode only in input")
    assert_eq(input_keys["<M-r>"][1], "toggle_reviewed", "<M-r> bound to toggle_reviewed in input")
    assert_eq(table.concat(input_keys["<M-r>"].mode, ","), "n,i", "<M-r> bound in n/i")
    assert_eq(list_keys["u"][1], "undo_file", "u bound to undo_file in list")
    assert_eq(list_keys["r"][1], "toggle_reviewed", "r bound to toggle_reviewed in list")

    -- Trigger toggle_reviewed action
    local refreshed = false
    local closed = false
    local mock_picker = {
      find = function()
        refreshed = true
      end,
      close = function()
        closed = true
      end,
    }
    captured_opts.actions.toggle_reviewed(mock_picker, items[1])
    assert_true(refreshed, "toggle_reviewed refreshed picker")
    assert_eq(items[1].change.reviewed, true, "item marked reviewed via picker action")

    -- Trigger undo_file action with vim.fn.confirm declined (2) -> file not undone
    local orig_confirm = vim.fn.confirm
    local confirm_calls = 0
    vim.fn.confirm = function()
      confirm_calls = confirm_calls + 1
      return 2
    end
    refreshed = false
    captured_opts.actions.undo_file(mock_picker, items[1])
    vim.fn.confirm = orig_confirm
    assert_eq(confirm_calls, 1, "undo_file prompted for confirmation")
    assert_eq(refreshed, false, "declined undo_file did not refresh/undo")
    assert_eq(#ai_review.get_changes(), 3, "declined undo_file left changes intact")

    -- Verify confirm defers open_diff via vim.schedule
    local orig_open_diff = ai_review.open_diff
    local opened_change = nil
    ai_review.open_diff = function(c)
      opened_change = c
    end
    captured_opts.confirm(mock_picker, items[1])
    assert_true(closed, "picker:close called synchronously")
    assert_eq(opened_change, nil, "open_diff deferred via vim.schedule")
    vim.wait(200, function()
      return opened_change ~= nil
    end)
    ai_review.open_diff = orig_open_diff
    assert_eq(opened_change, items[1].change, "open_diff ran in scheduled callback")

    -- Verify open_snapshots disables preview and defers set_base via vim.schedule
    local snap_opts = nil
    _G.Snacks = {
      picker = {
        pick = function(opts)
          snap_opts = opts
        end,
      },
    }
    ai_review.open_snapshots()
    assert_true(snap_opts ~= nil, "open_snapshots called Snacks.picker.pick")
    assert_eq(snap_opts.preview, "none", "open_snapshots sets preview = 'none'")
    assert_true(type(snap_opts.layout) == "table" and snap_opts.layout.preview == false, "open_snapshots sets layout.preview = false")

    local snap_closed = false
    local prev_base = ai_review.get_base()
    snap_opts.confirm({
      close = function()
        snap_closed = true
      end,
    }, snap_opts.items[1])
    assert_true(snap_closed, "open_snapshots confirm closed picker synchronously")
    assert_eq(ai_review.get_base(), prev_base, "open_snapshots set_base deferred via vim.schedule")
    vim.wait(200, function()
      return ai_review.get_base() == "HEAD"
    end)
    assert_eq(ai_review.get_base(), "HEAD", "open_snapshots set_base ran in scheduled callback")
    ai_review.set_base(prev_base)

    -- Test vim.ui.select fallback when Snacks is absent
    _G.Snacks = nil
    local orig_select = vim.ui.select
    local select_items = nil
    vim.ui.select = function(list, _opts, _cb)
      select_items = list
    end
    ai_review.open()
    vim.ui.select = orig_select
    assert_true(select_items ~= nil and #select_items == 3, "vim.ui.select fallback received 3 items")

    -- Undo repo1 only via undo_repo
    local ok_r, count_r = ai_review.undo_repo(repo1, { force = true })
    assert_true(ok_r, "undo_repo ok")
    assert_eq(count_r, 2, "undo_repo restored 2 files in repo1")
    assert_eq(#ai_review.get_changes(), 1, "only repo2 change remains")

    -- Clean up remaining change in repo2
    ai_review.undo_all({ force = true })
    assert_eq(#ai_review.get_changes(), 0, "all changes cleaned")
  end)

  -- Verify git.get_git_dir resolves .git directly (directory and gitfile)
  run_test("git.get_git_dir resolves .git directory and worktree/submodule gitdir file without shelling out", function()
    assert_eq(git.get_git_dir(repo1), repo1 .. "/.git", "get_git_dir returns .git directory directly")

    local fake_wt = tmp_root .. "/fake_wt"
    local fake_gd = tmp_root .. "/fake_gitdir"
    vim.fn.mkdir(fake_wt, "p")
    vim.fn.mkdir(fake_gd, "p")
    write_file(fake_wt .. "/.git", "gitdir: ../fake_gitdir\n")
    assert_eq(git.get_git_dir(fake_wt), fake_gd, "get_git_dir resolves relative gitdir file")
  end)

  run_test("core_changes.has_reviewed allows get_changes to skip hashing unreviewed files", function()
    ai_review.clear_reviewed()
    apply_ai_edits()
    local hash_calls = 0
    local orig_hash = fs.compute_change_hash
    fs.compute_change_hash = function(item)
      hash_calls = hash_calls + 1
      return orig_hash(item)
    end
    local changes = ai_review.get_changes()
    fs.compute_change_hash = orig_hash
    assert_eq(#changes, 3, "3 changes detected")
    assert_eq(hash_calls, 0, "no files hashed when none are marked reviewed")

    ai_review.toggle_reviewed(changes[1])
    hash_calls = 0
    fs.compute_change_hash = function(item)
      hash_calls = hash_calls + 1
      return orig_hash(item)
    end
    local changes2 = ai_review.get_changes()
    fs.compute_change_hash = orig_hash
    assert_eq(hash_calls, 1, "only the 1 reviewed file was hashed")
    assert_eq(changes2[1].reviewed, true, "reviewed item stayed reviewed")

    ai_review.clear_reviewed()
    ai_review.undo_all({ force = true })
  end)

  run_test("snacks preview memoizes lines, discards stale async previews, and updates toggle_reviewed in-place", function()
    local snacks_mod = require("ai_review.integrations.snacks")
    local captured = nil
    local orig_snacks = _G.Snacks
    _G.Snacks = {
      picker = {
        pick = function(opts)
          captured = opts
        end,
      },
    }

    local pending_cbs = {}
    local async_calls = 0
    local item_a = {
      text = "[ ] M +1 -0 [r] a.lua",
      change = { repo_root = "/tmp/r", repo_name = "r", path = "a.lua", status = "M", added = 1, removed = 0, base = "HEAD", reviewed = false },
    }
    local item_b = {
      text = "[ ] M +2 -0 [r] b.lua",
      change = { repo_root = "/tmp/r", repo_name = "r", path = "b.lua", status = "M", added = 2, removed = 0, base = "HEAD", reviewed = false },
    }

    snacks_mod.open_changes({
      title = "Test",
      get_items = function()
        return { item_a, item_b }
      end,
      format_change_line = core_changes.format_change_line,
      get_preview_lines = function()
        error("sync fallback should not run when async handler provided")
      end,
      get_unified_diff_async = function(change, cb)
        async_calls = async_calls + 1
        pending_cbs[#pending_cbs + 1] = { path = change.path, cb = cb }
      end,
      on_confirm = function() end,
      on_undo = function()
        return false
      end,
      on_toggle_reviewed = function(c)
        c.reviewed = not c.reviewed
        return c.reviewed
      end,
    })

    local rendered = {}
    local function make_ctx(it)
      return {
        item = it,
        preview = {
          reset = function() end,
          set_title = function() end,
          set_lines = function(_, lines)
            rendered[#rendered + 1] = { path = it.change.path, lines = lines }
          end,
          highlight = function() end,
        },
      }
    end

    -- Trigger preview A, then immediately preview B before A completes
    captured.preview(make_ctx(item_a))
    captured.preview(make_ctx(item_b))
    assert_eq(async_calls, 2, "two async preview fetches triggered")

    -- A resolves late -> cached, but NOT rendered because token is stale
    pending_cbs[1].cb({ "diff A" })
    assert_eq(#rendered, 0, "stale preview A discarded")

    -- B resolves -> rendered
    pending_cbs[2].cb({ "diff B" })
    assert_eq(#rendered, 1, "current preview B rendered")
    assert_eq(rendered[1].lines[1], "diff B", "preview B lines")

    -- Re-selecting A hits memoization cache with 0 new async calls
    captured.preview(make_ctx(item_a))
    assert_eq(async_calls, 2, "cached preview A did not re-fetch")
    assert_eq(#rendered, 2, "cached preview A rendered immediately")
    assert_eq(rendered[2].lines[1], "diff A", "cached preview A lines")

    -- toggle_reviewed updates item.change.reviewed and item.text in-place and calls picker.list:update without picker:find
    local list_updated = false
    local find_called = false
    captured.actions.toggle_reviewed({
      list = {
        update = function(_, opts)
          list_updated = opts and opts.force == true
        end,
      },
      find = function()
        find_called = true
      end,
    }, item_a)
    assert_eq(item_a.change.reviewed, true, "item_a marked reviewed in-place")
    assert_true(vim.startswith(item_a.text, "[x] "), "item_a.text updated in-place")
    assert_true(list_updated, "picker.list:update({ force = true }) called")
    assert_eq(find_called, false, "picker:find was NOT called on toggle_reviewed")

    _G.Snacks = orig_snacks
  end)

  local bash_cmd, bash_skip_reason = resolve_bash_cmd()

  run_test("scripts/ai-review-snapshot.sh creates compatible shadow snapshot", function()
    if not bash_cmd then
      print("SKIP: scripts/ai-review-snapshot.sh (" .. tostring(bash_skip_reason) .. ")")
      return
    end
    local script = plugin_root .. "/scripts/ai-review-snapshot.sh"
    local res = vim.system(
      { bash_cmd, script, "--label", "cli-hook-snap", repo1, repo2 },
      { text = true }
    ):wait()
    assert_eq(res.code, 0, "snapshot script exit code: " .. tostring(res.stderr))
    local cli_id = git.trim(res.stdout)
    assert_true(cli_id:match("^%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-%x%x%x%x$") ~= nil, "cli snapshot id: " .. cli_id)

    local snaps = ai_review.list_snapshots()
    local found = false
    for _, s in ipairs(snaps) do
      if s.id == cli_id then
        found = true
        assert_eq(s.label, "cli-hook-snap", "cli snapshot label")
        assert_eq(s.repo_count, 2, "cli snapshot spans both repos")
      end
    end
    assert_true(found, "cli snapshot visible in list_snapshots()")
    assert_eq(#list_leftover_temp_indexes(repo1), 0, "no temp index files leaked by script in repo1")
    assert_eq(#list_leftover_temp_indexes(repo2), 0, "no temp index files leaked by script in repo2")
  end)

  run_test("scripts/ai-review-snapshot.sh --workspace parses BOM, comments, trailing commas, and CRLF", function()
    if not bash_cmd then
      print("SKIP: scripts/ai-review-snapshot.sh --workspace (" .. tostring(bash_skip_reason) .. ")")
      return
    end
    local ws_file = tmp_root .. "/test.code-workspace"
    local ws_content = "\xEF\xBB\xBF"
      .. "{\r\n"
      .. "  /* leading block comment */\r\n"
      .. "  \"folders\": [\r\n"
      .. "    { \"name\": \"http://example.com /* keep */\", \"path\": \"repo1\" }, // inline comment\r\n"
      .. "    { \"path\": \"repo2\", /* trailing comma */ },\r\n"
      .. "  ],\r\n"
      .. "}\r\n"
    write_file(ws_file, ws_content)

    local script = plugin_root .. "/scripts/ai-review-snapshot.sh"
    local res = vim.system(
      { bash_cmd, script, "--label", "ws-hook-snap", "--workspace", ws_file },
      { text = true }
    ):wait()
    assert_eq(res.code, 0, "workspace snapshot script exit code: " .. tostring(res.stderr))
    local ws_id = git.trim(res.stdout)
    assert_true(ws_id:match("^%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-%x%x%x%x$") ~= nil, "ws snapshot id: " .. ws_id)

    local snaps = ai_review.list_snapshots()
    local found = false
    for _, s in ipairs(snaps) do
      if s.id == ws_id then
        found = true
        assert_eq(s.label, "ws-hook-snap", "ws snapshot label")
        assert_eq(s.repo_count, 2, "ws snapshot spans both repos")
      end
    end
    assert_true(found, "workspace snapshot visible in list_snapshots()")
    assert_eq(#list_leftover_temp_indexes(repo1), 0, "no temp index leaked by ws script in repo1")
    assert_eq(#list_leftover_temp_indexes(repo2), 0, "no temp index leaked by ws script in repo2")
  end)
end)

cleanup()

if not suite_ok then
  print("SUITE ERROR: " .. tostring(suite_err))
  vim.cmd("cquit 1")
end

print(string.format("\nSummary: %d passed, %d failed", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
vim.cmd("qall!")
