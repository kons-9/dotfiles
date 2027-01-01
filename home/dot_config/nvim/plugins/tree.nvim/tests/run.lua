-- Headless test suite for tree.nvim.
-- Run: nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua" -c "qa!"

local passed = 0
local failed = 0

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(
      string.format("%s\n  expected: %s\n  actual:   %s", msg or "assert_eq failed", vim.inspect(expected), vim.inspect(actual)),
      2
    )
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg or "assert_true failed", 2)
  end
end

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("PASS: " .. name)
  else
    failed = failed + 1
    print("FAIL: " .. name .. "\n  " .. tostring(err))
  end
end

local function read_file(path)
  local f, err = io.open(path, "rb")
  assert(f, "failed to open " .. path .. ": " .. tostring(err))
  local data = f:read("*a")
  f:close()
  return data
end

local function write_file(path, content)
  local f, err = io.open(path, "wb")
  assert(f, "failed to write " .. path .. ": " .. tostring(err))
  f:write(content or "")
  f:close()
end

---------------------------------------------------------------------------
-- 1. Architecture & core purity tests
---------------------------------------------------------------------------
test("architecture: only core/ and integrations/ subdirs under lua/tree/", function()
  local uv = vim.uv or vim.loop
  local handle = assert(uv.fs_scandir("lua/tree"))
  local dirs = {}
  while true do
    local name, ftype = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if ftype == "directory" then
      dirs[#dirs + 1] = name
    end
  end
  table.sort(dirs)
  assert_eq(#dirs, 2, "expected exactly 2 subdirs under lua/tree")
  assert_eq(dirs[1], "core", "first subdir must be core")
  assert_eq(dirs[2], "integrations", "second subdir must be integrations")
end)

test("core purity: zero vim.* and zero box-drawing chars, runs with _G.vim = nil via dofile", function()
  local core_files = {
    "lua/tree/core/path.lua",
    "lua/tree/core/registry.lua",
    "lua/tree/core/planner.lua",
  }
  local forbidden = { "vim%.", "├", "└", "│", "─", "▾", "▸" }
  for _, path in ipairs(core_files) do
    local content = read_file(path)
    for _, pat in ipairs(forbidden) do
      assert_true(content:find(pat) == nil, path .. " must not contain forbidden pattern: " .. pat)
    end
  end

  local saved_vim = _G.vim
  local saved_path = package.loaded["tree.core.path"]
  local saved_reg = package.loaded["tree.core.registry"]
  local saved_plan = package.loaded["tree.core.planner"]
  local ok, err = pcall(function()
    _G.vim = nil
    package.loaded["tree.core.path"] = dofile("lua/tree/core/path.lua")
    local Registry = dofile("lua/tree/core/registry.lua")
    local planner = dofile("lua/tree/core/planner.lua")

    local reg = Registry.new({ is_windows = false })
    local e1 = reg:register({ path = "/root/a.lua", parent_path = "/root", name = "a.lua", is_dir = false })
    local e2 = reg:register({ path = "/root/b.lua", parent_path = "/root", name = "b.lua", is_dir = false })
    assert(e1.id == "001", "expected 001")
    assert(e2.id == "002", "expected 002")
    assert(reg:get_by_id("001").path == "/root/a.lua", "lookup by id failed")
    assert(reg:get_by_path("/root/b.lua").id == "002", "lookup by path failed")

    local ops, perr = planner.plan(reg:entries(), {
      { id = "001", parent_path = "/root", name = "a_new.lua", is_dir = false },
      { id = "002", parent_path = "/root", name = "b.lua", is_dir = false },
    }, { is_windows = false })
    assert(perr == nil, "unexpected planner error: " .. tostring(perr))
    assert(#ops == 1 and ops[1].op == "move", "expected 1 move op")
  end)
  _G.vim = saved_vim
  package.loaded["tree.core.path"] = saved_path
  package.loaded["tree.core.registry"] = saved_reg
  package.loaded["tree.core.planner"] = saved_plan
  assert_true(ok, "purity test failed under _G.vim = nil: " .. tostring(err))
end)

---------------------------------------------------------------------------
-- 2. Planner tests
---------------------------------------------------------------------------
local planner = require("tree.core.planner")

---Simulate executing ops on an in-memory map { path -> { is_dir, content } }.
local function simulate_ops(initial, ops)
  local state = {}
  for k, v in pairs(initial) do
    state[k] = { is_dir = v.is_dir, content = v.content }
  end

  local function is_desc(child, parent)
    return child:sub(1, #parent + 1) == parent .. "/"
  end

  for _, op in ipairs(ops) do
    if op.op == "create" then
      assert_true(state[op.target] == nil or op.is_dir, "create target already exists: " .. op.target)
      state[op.target] = { is_dir = op.is_dir, content = op.is_dir and nil or "" }
    elseif op.op == "delete" then
      assert_true(state[op.target] ~= nil, "delete target missing: " .. op.target)
      for p in pairs(state) do
        if p == op.target or is_desc(p, op.target) then
          state[p] = nil
        end
      end
    elseif op.op == "move" then
      assert_true(state[op.src] ~= nil, "move src missing: " .. op.src)
      assert_true(state[op.dst] == nil, "move dst already exists: " .. op.dst)
      local moved = {}
      for p, v in pairs(state) do
        if p == op.src then
          moved[op.dst] = v
          state[p] = nil
        elseif is_desc(p, op.src) then
          local rest = p:sub(#op.src + 1)
          moved[op.dst .. rest] = v
          state[p] = nil
        end
      end
      for p, v in pairs(moved) do
        state[p] = v
      end
    elseif op.op == "copy" then
      assert_true(state[op.src] ~= nil, "copy src missing: " .. op.src)
      assert_true(state[op.dst] == nil, "copy dst already exists: " .. op.dst)
      local copied = {}
      for p, v in pairs(state) do
        if p == op.src then
          copied[op.dst] = { is_dir = v.is_dir, content = v.content }
        elseif is_desc(p, op.src) then
          local rest = p:sub(#op.src + 1)
          copied[op.dst .. rest] = { is_dir = v.is_dir, content = v.content }
        end
      end
      for p, v in pairs(copied) do
        state[p] = v
      end
    end
  end
  return state
end

test("planner: rename, move, copy (kept & moved), delete, create file/dir", function()
  local before = {
    { id = "001", path = "/r/a.lua", parent_path = "/r", name = "a.lua", is_dir = false },
    { id = "002", path = "/r/b.lua", parent_path = "/r", name = "b.lua", is_dir = false },
    { id = "003", path = "/r/c.lua", parent_path = "/r", name = "c.lua", is_dir = false },
    { id = "004", path = "/r/d.lua", parent_path = "/r", name = "d.lua", is_dir = false },
    { id = "005", path = "/r/sub", parent_path = "/r", name = "sub", is_dir = true },
  }
  local after = {
    -- 001 renamed
    { id = "001", parent_path = "/r", name = "a_ren.lua", is_dir = false },
    -- 002 kept + copied into /r/sub
    { id = "002", parent_path = "/r", name = "b.lua", is_dir = false },
    { id = "002", parent_path = "/r/sub", name = "b_copy.lua", is_dir = false },
    -- 003 moved to c1 AND copied to c2 (neither keeps /r/c.lua)
    { id = "003", parent_path = "/r", name = "c1.lua", is_dir = false },
    { id = "003", parent_path = "/r", name = "c2.lua", is_dir = false },
    -- 004 deleted (absent)
    -- 005 unchanged
    { id = "005", parent_path = "/r", name = "sub", is_dir = true },
    -- newly created dir and file
    { id = nil, parent_path = "/r", name = "newdir", is_dir = true },
    { id = nil, parent_path = "/r/newdir", name = "new.lua", is_dir = false },
  }

  local ops, err = planner.plan(before, after, { is_windows = false })
  assert_eq(err, nil, "expected no error")

  local final = simulate_ops({
    ["/r/a.lua"] = { is_dir = false, content = "A" },
    ["/r/b.lua"] = { is_dir = false, content = "B" },
    ["/r/c.lua"] = { is_dir = false, content = "C" },
    ["/r/d.lua"] = { is_dir = false, content = "D" },
    ["/r/sub"] = { is_dir = true },
    ["/r/sub/hidden.lua"] = { is_dir = false, content = "H" },
  }, ops)

  assert_eq(final["/r/a.lua"], nil)
  assert_eq(final["/r/a_ren.lua"].content, "A")
  assert_eq(final["/r/b.lua"].content, "B")
  assert_eq(final["/r/sub/b_copy.lua"].content, "B")
  assert_eq(final["/r/c.lua"], nil)
  assert_eq(final["/r/c1.lua"].content, "C")
  assert_eq(final["/r/c2.lua"].content, "C")
  assert_eq(final["/r/d.lua"], nil)
  assert_eq(final["/r/sub/hidden.lua"].content, "H", "collapsed descendant must not be deleted")
  assert_true(final["/r/newdir"].is_dir)
  assert_eq(final["/r/newdir/new.lua"].content, "")
end)

test("planner: swap cycle (a <-> b) via temp hop", function()
  local before = {
    { id = "001", path = "/r/a.lua", parent_path = "/r", name = "a.lua", is_dir = false },
    { id = "002", path = "/r/b.lua", parent_path = "/r", name = "b.lua", is_dir = false },
  }
  local after = {
    { id = "001", parent_path = "/r", name = "b.lua", is_dir = false },
    { id = "002", parent_path = "/r", name = "a.lua", is_dir = false },
  }
  local ops, err = planner.plan(before, after, { is_windows = false })
  assert_eq(err, nil)
  assert_eq(#ops, 3, "swap cycle requires 3 moves via temp hop")

  local final = simulate_ops({
    ["/r/a.lua"] = { is_dir = false, content = "FROM_A" },
    ["/r/b.lua"] = { is_dir = false, content = "FROM_B" },
  }, ops)
  assert_eq(final["/r/a.lua"].content, "FROM_B")
  assert_eq(final["/r/b.lua"].content, "FROM_A")
end)

test("planner: parent + child simultaneous rename", function()
  local before = {
    { id = "001", path = "/r/dir", parent_path = "/r", name = "dir", is_dir = true },
    { id = "002", path = "/r/dir/x.lua", parent_path = "/r/dir", name = "x.lua", is_dir = false },
    { id = "003", path = "/r/dir/stay.lua", parent_path = "/r/dir", name = "stay.lua", is_dir = false },
  }
  local after = {
    { id = "001", parent_path = "/r", name = "dir2", is_dir = true },
    { id = "002", parent_path = "/r/dir2", name = "y.lua", is_dir = false },
    { id = "003", parent_path = "/r/dir2", name = "stay.lua", is_dir = false },
  }
  local ops, err = planner.plan(before, after, { is_windows = false })
  assert_eq(err, nil)
  assert_eq(#ops, 2, "expected parent move + child rename only (stay.lua needs no op)")

  local final = simulate_ops({
    ["/r/dir"] = { is_dir = true },
    ["/r/dir/x.lua"] = { is_dir = false, content = "X" },
    ["/r/dir/stay.lua"] = { is_dir = false, content = "S" },
  }, ops)
  assert_eq(final["/r/dir"], nil)
  assert_eq(final["/r/dir2/y.lua"].content, "X")
  assert_eq(final["/r/dir2/stay.lua"].content, "S")
end)

test("planner: evacuate kept child before deleting parent dir", function()
  local before = {
    { id = "001", path = "/r/old", parent_path = "/r", name = "old", is_dir = true },
    { id = "002", path = "/r/old/save.lua", parent_path = "/r/old", name = "save.lua", is_dir = false },
  }
  local after = {
    { id = "002", parent_path = "/r", name = "save.lua", is_dir = false },
  }
  local ops, err = planner.plan(before, after, { is_windows = false })
  assert_eq(err, nil)

  local final = simulate_ops({
    ["/r/old"] = { is_dir = true },
    ["/r/old/save.lua"] = { is_dir = false, content = "SAVED" },
  }, ops)
  assert_eq(final["/r/old"], nil)
  assert_eq(final["/r/save.lua"].content, "SAVED")
end)

test("planner: duplicate destination conflict error", function()
  local before = {
    { id = "001", path = "/r/a.lua", parent_path = "/r", name = "a.lua", is_dir = false },
    { id = "002", path = "/r/b.lua", parent_path = "/r", name = "b.lua", is_dir = false },
  }
  local after = {
    { id = "001", parent_path = "/r", name = "same.lua", is_dir = false },
    { id = "002", parent_path = "/r", name = "same.lua", is_dir = false },
  }
  local ops, err = planner.plan(before, after, { is_windows = false })
  assert_eq(ops, nil)
  assert_true(err ~= nil and err:find("duplicate destination", 1, true) ~= nil, "expected duplicate error, got: " .. tostring(err))
end)

test("planner: moving directory into itself error", function()
  local before = {
    { id = "001", path = "/r/dir", parent_path = "/r", name = "dir", is_dir = true },
  }
  local after = {
    { id = "001", parent_path = "/r/dir/sub", name = "dir", is_dir = true },
  }
  local ops, err = planner.plan(before, after, { is_windows = false })
  assert_eq(ops, nil)
  assert_true(err ~= nil and err:find("into itself", 1, true) ~= nil, "expected dir-into-self error, got: " .. tostring(err))
end)

test("planner: Windows case-only rename uses temp hop", function()
  local before = {
    { id = "001", path = "C:/r/foo.lua", parent_path = "C:/r", name = "foo.lua", is_dir = false },
  }
  local after = {
    { id = "001", parent_path = "C:/r", name = "Foo.lua", is_dir = false },
  }
  local ops, err = planner.plan(before, after, { is_windows = true })
  assert_eq(err, nil)
  assert_eq(#ops, 2, "case-only rename on Windows must use 2-step temp hop")
  assert_eq(ops[1].src, "C:/r/foo.lua")
  assert_eq(ops[2].dst, "C:/r/Foo.lua")
end)

---------------------------------------------------------------------------
-- 3. Renderer & previous-line placement rule tests
---------------------------------------------------------------------------
local Registry = require("tree.core.registry")
local renderer = require("tree.renderer")

test("renderer: render + unmodified round-trip produces 0 ops", function()
  local tree_data = {
    ["/ws/plugins"] = {
      { name = "ai-review.nvim", is_dir = true },
      { name = "pr-review.nvim", is_dir = true },
      { name = "workspace.nvim", is_dir = true },
    },
    ["/ws/plugins/ai-review.nvim"] = {
      { name = "changes.lua", is_dir = false },
      { name = "init.lua", is_dir = false },
    },
    ["/ws/plugins/pr-review.nvim"] = {
      { name = "snapshot.lua", is_dir = false },
    },
    ["/ws/plugins/workspace.nvim"] = {},
  }
  local roots = { { name = "plugins", path = "/ws/plugins" } }
  local expanded = { ["/ws/plugins/ai-review.nvim"] = true }
  local reg = Registry.new({ is_windows = false })
  local res = renderer.render(roots, expanded, reg, function(d)
    return tree_data[d] or {}
  end)

  assert_eq(res.lines[1], "plugins/")
  assert_eq(res.lines[2], "/001 ├─ ▾ ai-review.nvim/")
  assert_eq(res.lines[3], "/002 │  ├─ changes.lua")
  assert_eq(res.lines[4], "/003 │  └─ init.lua")
  assert_eq(res.lines[5], "/004 ├─ ▸ pr-review.nvim/")
  assert_eq(res.lines[6], "/005 └─ ▸ workspace.nvim/")

  local parsed = renderer.parse(res.lines, roots, res.line_meta)
  local ops, err = planner.plan(res.visible_entries, parsed, { is_windows = false })
  assert_eq(err, nil)
  assert_eq(#ops, 0, "unmodified tree must produce 0 ops")
end)

test("renderer placement rule: deep pasted line under collapsed ▸ vs expanded ▾ dir", function()
  local roots = { { name = "plugins", path = "/ws/plugins" } }

  -- Case A: Paste deep line under collapsed `/006 ├─ ▸ pr-review.nvim/`
  local lines_collapsed = {
    "plugins/",
    "/001 ├─ ▾ ai-review.nvim/",
    "/002 │  ├─ changes.lua",
    "/003 │  └─ init.lua",
    "/006 ├─ ▸ pr-review.nvim/",
    "/005 │  │  │  └─ snapshot.lua",
    "/007 └─ ▸ workspace.nvim/",
  }
  local parsed_collapsed = renderer.parse(lines_collapsed, roots, nil)
  local snap_a = nil
  for _, e in ipairs(parsed_collapsed) do
    if e.id == "005" then
      snap_a = e
    end
  end
  assert_true(snap_a ~= nil, "005 must be parsed")
  assert_eq(snap_a.parent_path, "/ws/plugins", "pasted under ▸ pr-review.nvim/ must be sibling in plugins, NOT inside it")
  assert_eq(snap_a.name, "snapshot.lua")

  local reformatted_a = renderer.reformat_lines(lines_collapsed, roots, nil)
  assert_eq(reformatted_a[5], "/006 ├─ ▸ pr-review.nvim/")
  assert_eq(reformatted_a[6], "/005 ├─ snapshot.lua", "reformat_lines must snap visual prefix to sibling level")
  assert_eq(reformatted_a[7], "/007 └─ ▸ workspace.nvim/")

  -- Case B: Paste deep line under expanded `/006 ├─ ▾ pr-review.nvim/`
  local lines_expanded = {
    "plugins/",
    "/001 ├─ ▾ ai-review.nvim/",
    "/002 │  ├─ changes.lua",
    "/003 │  └─ init.lua",
    "/006 ├─ ▾ pr-review.nvim/",
    "/005 │  │  │  └─ snapshot.lua",
    "/007 └─ ▸ workspace.nvim/",
  }
  local parsed_expanded = renderer.parse(lines_expanded, roots, nil)
  local snap_b = nil
  for _, e in ipairs(parsed_expanded) do
    if e.id == "005" then
      snap_b = e
    end
  end
  assert_true(snap_b ~= nil)
  assert_eq(snap_b.parent_path, "/ws/plugins/pr-review.nvim", "pasted under ▾ pr-review.nvim/ must be child inside it")

  local reformatted_b = renderer.reformat_lines(lines_expanded, roots, nil)
  assert_eq(reformatted_b[5], "/006 ├─ ▾ pr-review.nvim/")
  assert_eq(reformatted_b[6], "/005 │  └─ snapshot.lua", "reformat_lines must snap visual prefix to child level")
  assert_eq(reformatted_b[7], "/007 └─ ▸ workspace.nvim/")
end)

test("renderer placement rule: shallow line pasted under deep expanded dir (with line_meta)", function()
  local tree_data = {
    ["/ws/plugins"] = {
      { name = "ai-review.nvim", is_dir = true },
      { name = "top.lua", is_dir = false },
    },
    ["/ws/plugins/ai-review.nvim"] = {
      { name = "sub", is_dir = true },
    },
    ["/ws/plugins/ai-review.nvim/sub"] = {
      { name = "deep.lua", is_dir = false },
    },
  }
  local roots = { { name = "plugins", path = "/ws/plugins" } }
  local expanded = {
    ["/ws/plugins/ai-review.nvim"] = true,
    ["/ws/plugins/ai-review.nvim/sub"] = true,
  }
  local reg = Registry.new({ is_windows = false })
  local res = renderer.render(roots, expanded, reg, function(d)
    return tree_data[d] or {}
  end)

  -- Copy-paste `/004 └─ top.lua` directly under `/002 │  └─ ▾ sub/`
  local edited = {
    res.lines[1], -- plugins/
    res.lines[2], -- /001 ├─ ▾ ai-review.nvim/
    res.lines[3], -- /002 │  └─ ▾ sub/
    res.lines[5], -- /004 └─ top.lua  <-- pasted shallow line under deep expanded dir!
    res.lines[4], -- /003 │     └─ deep.lua
    res.lines[5], -- /004 └─ top.lua  (original)
  }

  local parsed = renderer.parse(edited, roots, res.line_meta)
  local parents = {}
  for _, e in ipairs(parsed) do
    if e.id == "004" then
      parents[#parents + 1] = e.parent_path
    end
  end
  assert_eq(#parents, 2)
  assert_eq(parents[1], "/ws/plugins/ai-review.nvim/sub", "pasted shallow line under ▾ sub/ must become child of sub/")
  assert_eq(parents[2], "/ws/plugins", "original line must remain in plugins/")
end)

test("renderer: multi-root workspace rendering and parsing", function()
  local roots = {
    { name = "app", path = "/ws/app" },
    { name = "lib", path = "/ws/lib" },
  }
  local tree_data = {
    ["/ws/app"] = { { name = "main.lua", is_dir = false } },
    ["/ws/lib"] = { { name = "util.lua", is_dir = false } },
  }
  local expanded = { ["/ws/app"] = true }
  local reg = Registry.new({ is_windows = false })
  local res = renderer.render(roots, expanded, reg, function(d)
    return tree_data[d] or {}
  end)

  assert_eq(res.lines[1], "▾ app/")
  assert_eq(res.lines[2], "/001 └─ main.lua")
  assert_eq(res.lines[3], "▸ lib/")

  local parsed = renderer.parse(res.lines, roots, res.line_meta)
  assert_eq(#parsed, 1)
  assert_eq(parsed[1].parent_path, "/ws/app")
  assert_eq(parsed[1].name, "main.lua")
end)

---------------------------------------------------------------------------
-- 4. End-to-end filesystem + Tree buffer test in temp dir
---------------------------------------------------------------------------
test("tree buffer: toggle dotfiles without losing cursor or unsaved edits", function()
  local tree = require("tree")
  local root = vim.fn.tempname()
  vim.fn.mkdir(root, "p")
  vim.fn.mkdir(root .. "/.private", "p")
  write_file(root .. "/.env", "hidden")
  write_file(root .. "/visible.lua", "visible")
  tree.setup({ show_hidden = false })
  local buf = tree.open(root)

  local function lines()
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  local ok, err = pcall(function()
    assert_eq(#lines(), 2)
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    tree.toggle_hidden()
    assert_eq(#lines(), 4)
    assert_true(lines()[2]:find(".private/", 1, true) ~= nil)
    assert_true(lines()[3]:find(".env", 1, true) ~= nil)
    assert_eq(vim.api.nvim_win_get_cursor(0)[1], 4)

    vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "new.lua" })
    local edited = lines()
    tree.toggle_hidden()
    assert_true(vim.deep_equal(lines(), edited), "toggle must preserve unsaved edits")
    assert_true(vim.bo[buf].modified)
    -- M.open() must also preserve unsaved edits on an existing modified tree buffer
    tree.open(root)
    assert_true(vim.deep_equal(lines(), edited), "open() must preserve unsaved edits")
    assert_true(vim.bo[buf].modified)
    tree.refresh()
    assert_eq(#lines(), 4)
    tree.toggle_hidden()
    assert_eq(#lines(), 2)
    assert_eq(vim.api.nvim_win_get_cursor(0)[1], 2)
  end)

  vim.api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(root, "rf")
  assert_true(ok, tostring(err))
end)

test("tree buffer: g. filtering uses Git ignore rules without hiding tracked or negated files", function()
  if vim.fn.executable("git") ~= 1 then
    return
  end
  local fs = require("tree.integrations.fs")
  local tree = require("tree")
  local root = fs.normalize_path(vim.fn.tempname())
  local child = root .. "/child dir"
  assert_true(fs.mkdir_p(child .. "/ignored dir"))
  local buf
  local ok, err = pcall(function()
    local function git(args)
      local result = vim.system(vim.list_extend({ "git" }, args), { cwd = root }):wait()
      assert_eq(result.code, 0, result.stderr)
    end
    git({ "init", "-q" })
    write_file(root .. "/.gitignore", "*.log\n!keep.log\nignored dir/\n")
    for _, name in ipairs({ "ignored space.log", "tracked.log", "keep.log" }) do
      write_file(child .. "/" .. name, name)
    end
    git({ "add", "-f", "child dir/tracked.log" })

    tree.setup({ show_hidden = false })
    buf = tree.open(child)
    local function includes(name)
      return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find(name, 1, true) ~= nil
    end
    assert_true(
      vim.wait(5000, function()
        return not includes("ignored space.log") and not includes("ignored dir/")
      end, 20),
      "async git ignore check did not hide ignored entries in time"
    )
    assert_true(not includes("ignored space.log"))
    assert_true(not includes("ignored dir/"))
    assert_true(includes("tracked.log"))
    assert_true(includes("keep.log"))
    tree.toggle_hidden()
    assert_true(includes("ignored space.log"))
    assert_true(includes("ignored dir/"))
    tree.toggle_hidden()
    assert_true(not includes("ignored space.log"))
  end)
  if buf then
    vim.api.nvim_buf_delete(buf, { force = true })
  end
  vim.fn.delete(root, "rf")
  assert_true(ok, tostring(err))
end)

test("tree buffer: external open uses the selected path for files and directories", function()
  local tree = require("tree")
  local fs = require("tree.integrations.fs")
  local root = fs.normalize_path(vim.fn.tempname())
  assert_true(fs.mkdir_p(root .. "/some dir"))
  write_file(root .. "/some file.txt", "file")
  local buf = tree.open(root)
  local original_open = vim.ui.open
  local opened = {}
  vim.ui.open = function(path)
    opened[#opened + 1] = path
  end
  local ok, err = pcall(function()
    for _, row in ipairs({ 2, 3 }) do
      vim.api.nvim_win_set_cursor(0, { row, 0 })
      tree.open_external()
    end
    assert_eq(#opened, 2)
    assert_eq(opened[1], root .. "/some dir")
    assert_eq(opened[2], root .. "/some file.txt")
  end)
  vim.ui.open = original_open
  vim.api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(root, "rf")
  assert_true(ok, tostring(err))
end)

test("end-to-end: open tree buffer, bulk rename + copy under collapsed dir + delete + create -> :w -> verify disk", function()
  local fs = require("tree.integrations.fs")
  local tree = require("tree")

  local tmp_root = fs.normalize_path(vim.fn.tempname())
  assert_true(fs.mkdir_p(tmp_root))
  assert_true(fs.mkdir_p(fs.join_path(tmp_root, "collapsed_dir")))
  assert_true(fs.mkdir_p(fs.join_path(tmp_root, "open_dir")))

  write_file(fs.join_path(tmp_root, "a.lua"), "content-a")
  write_file(fs.join_path(tmp_root, "del.lua"), "content-del")
  write_file(fs.join_path(tmp_root, "collapsed_dir", "inside.lua"), "keep-me")
  write_file(fs.join_path(tmp_root, "open_dir", "nested.lua"), "content-nested")

  local ok_e2e, err_e2e = pcall(function()
    -- Open a.lua in a real buffer to verify buffer name update on rename.
    vim.cmd.edit(vim.fn.fnameescape(fs.join_path(tmp_root, "a.lua")))
    local tracked_buf = vim.api.nvim_get_current_buf()

    tree.setup({ confirm = false, show_hidden = false })
    local tbuf = tree.open(tmp_root)

    -- Verify buffer.lua does not hardcode buffer-local keymaps
    assert_eq(#vim.api.nvim_buf_get_keymap(tbuf, "n"), 0, "tree buffer must not hardcode buffer keymaps")

    -- Expand open_dir via tree.enter() so nested.lua is visible with deep prefix.
    local buffer_mod = require("tree.buffer")
    local st = buffer_mod.get_state(tbuf)
    assert_true(st ~= nil, "tree buffer state must exist")
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    tree.enter()

    local lines = vim.api.nvim_buf_get_lines(tbuf, 0, -1, false)
    -- Expected sorted order:
    -- 1: <root>/
    -- 2: /001 ├─ ▸ collapsed_dir/
    -- 3: /002 ├─ ▾ open_dir/
    -- 4: /003 │  └─ nested.lua
    -- 5: /004 ├─ a.lua
    -- 6: /005 └─ del.lua
    assert_eq(#lines, 6, "expected 6 lines in tree buffer, got: " .. vim.inspect(lines))

    local nested_line = lines[4]
    local a_line_renamed = lines[5]:gsub("a%.lua$", "a_renamed.lua")

    -- Simulate user edits:
    -- 1. Copy deep `nested.lua` right under collapsed `▸ collapsed_dir/` (should copy to tmp_root/nested.lua!)
    -- 2. Rename `a.lua` -> `a_renamed.lua`
    -- 3. Delete `del.lua`
    -- 4. Create `created.lua` and `created_dir/`
    local edited = {
      lines[1],
      lines[2], -- /001 ├─ ▸ collapsed_dir/
      nested_line, -- pasted deep line under collapsed dir!
      lines[3], -- /002 ├─ ▾ open_dir/
      lines[4], -- /003 │  └─ nested.lua (original stays)
      a_line_renamed, -- /004 ├─ a_renamed.lua
      "created.lua",
      "created_dir/",
    }

    vim.api.nvim_buf_set_lines(tbuf, 0, -1, false, edited)
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = tbuf })

    -- Verify TextChanged snapped the pasted nested.lua to sibling level of collapsed_dir/!
    local snapped = vim.api.nvim_buf_get_lines(tbuf, 0, -1, false)
    assert_true(
      snapped[3]:match("^/%d+ ├─ nested%.lua$") ~= nil,
      "TextChanged must snap pasted line to sibling prefix, got: " .. tostring(snapped[3])
    )

    -- Execute :write (BufWriteCmd)
    vim.cmd("write")

    -- Verify disk state matches exactly!
    assert_true(not fs.exists(fs.join_path(tmp_root, "a.lua")), "a.lua must be moved away")
    assert_true(fs.is_file(fs.join_path(tmp_root, "a_renamed.lua")), "a_renamed.lua must exist")
    assert_eq(read_file(fs.join_path(tmp_root, "a_renamed.lua")), "content-a")

    -- Verify open buffer name updated to a_renamed.lua!
    assert_eq(
      fs.path_key(vim.api.nvim_buf_get_name(tracked_buf)),
      fs.path_key(fs.join_path(tmp_root, "a_renamed.lua")),
      "open buffer must track renamed file"
    )

    -- Verify copy landed in tmp_root (sibling of collapsed_dir), NOT inside collapsed_dir!
    assert_true(fs.is_file(fs.join_path(tmp_root, "nested.lua")), "copied nested.lua must be in tmp_root")
    assert_eq(read_file(fs.join_path(tmp_root, "nested.lua")), "content-nested")
    assert_true(not fs.exists(fs.join_path(tmp_root, "collapsed_dir", "nested.lua")), "must NOT copy inside collapsed_dir")
    assert_true(fs.is_file(fs.join_path(tmp_root, "open_dir", "nested.lua")), "original nested.lua must remain")

    -- Verify collapsed_dir/inside.lua untouched!
    assert_eq(read_file(fs.join_path(tmp_root, "collapsed_dir", "inside.lua")), "keep-me")

    -- Verify del.lua deleted!
    assert_true(not fs.exists(fs.join_path(tmp_root, "del.lua")), "del.lua must be deleted")

    -- Verify created.lua & created_dir/ created!
    assert_true(fs.is_file(fs.join_path(tmp_root, "created.lua")), "created.lua must exist")
    assert_true(fs.is_dir(fs.join_path(tmp_root, "created_dir")), "created_dir/ must exist")

    -- Verify buffer modified reset to false after write.
    assert_eq(vim.bo[tbuf].modified, false, "buffer modified must be false after :w")

    -- Verify workspace.nvim integration with mocked workspace module.
    local ws_dir_1 = fs.join_path(tmp_root, "open_dir")
    local ws_dir_2 = fs.join_path(tmp_root, "collapsed_dir")
    package.loaded["workspace"] = {
      current = function()
        return { name = "test-ws", folders = { { name = "open_dir", path = ws_dir_1 }, { name = "collapsed_dir", path = ws_dir_2 } } }
      end,
      get_folders = function()
        return { { name = "open_dir", path = ws_dir_1 }, { name = "collapsed_dir", path = ws_dir_2 } }
      end,
    }
    local ws_buf = tree.open()
    local ws_lines = vim.api.nvim_buf_get_lines(ws_buf, 0, -1, false)
    assert_eq(ws_lines[1], "▾ open_dir/")
    -- Calling tree.parent() in workspace multi-root mode must stay at workspace top.
    tree.parent()
    local ws_lines_after = vim.api.nvim_buf_get_lines(ws_buf, 0, -1, false)
    assert_eq(ws_lines_after[1], "▾ open_dir/", "parent() must stay at workspace top in multi-root mode")
    package.loaded["workspace"] = nil

    -- Close cleanly via toggle.
    tree.toggle()
  end)

  fs.delete(tmp_root, true)
  assert_true(ok_e2e, "end-to-end test failed: " .. tostring(err_e2e))
end)

test("remembers expanded state across reopen and reveals current file", function()
  local fs = require("tree.integrations.fs")
  local tree = require("tree")

  local tmp_root = fs.normalize_path(vim.fn.tempname() .. "_tree_state_test")
  local deep_file = tmp_root .. "/dir_a/sub/target.lua"
  local other_dir = tmp_root .. "/dir_b"

  local ok_t, err_t = pcall(function()
    assert_true(fs.create(tmp_root .. "/dir_a/sub", true))
    assert_true(fs.create(deep_file, false))
    assert_true(fs.create(other_dir, true))
    assert_true(fs.create(other_dir .. "/note.txt", false))

    -- Open deep_file first, then open tree at tmp_root: should auto-expand ancestors & focus target.lua
    vim.cmd.edit(vim.fn.fnameescape(deep_file))
    local buf, win = tree.open(tmp_root)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local row = vim.api.nvim_win_get_cursor(win)[1]
    assert_true(lines[row] and lines[row]:find("target.lua", 1, true) ~= nil, "cursor should focus target.lua, got: " .. tostring(lines[row]))

    -- Close and reopen from an unrelated scratch buffer: dir_a/sub must remain expanded!
    tree.toggle()
    vim.cmd.enew()
    local buf2 = tree.open(tmp_root)
    local lines2 = vim.api.nvim_buf_get_lines(buf2, 0, -1, false)
    local joined = table.concat(lines2, "\n")
    assert_true(joined:find("target.lua", 1, true) ~= nil, "expanded state should persist across reopen")

    -- Calling tree.paste() on collapsed `dir_b/` must expand it and paste inside `dir_b/`.
    local target_row, dir_b_row
    for i, l in ipairs(lines2) do
      if l:find("target.lua", 1, true) then target_row = i end
      if l:find("▸ dir_b/", 1, true) then dir_b_row = i end
    end
    assert_true(target_row ~= nil and dir_b_row ~= nil, "expected target.lua and collapsed dir_b/")
    local win2 = vim.fn.bufwinid(buf2)
    vim.api.nvim_win_set_cursor(win2, { target_row, 0 })
    vim.cmd("normal! yy")
    vim.api.nvim_win_set_cursor(win2, { dir_b_row, 0 })
    tree.paste()
    local lines_after_p = vim.api.nvim_buf_get_lines(buf2, 0, -1, false)
    local state2 = require("tree.buffer").get_state(buf2)
    local parsed = require("tree.renderer").parse(lines_after_p, state2.roots, state2.line_meta)
    local found_in_dir_b = false
    for _, e in ipairs(parsed) do
      if e.name == "target.lua" and fs.path_key(e.parent_path) == fs.path_key(other_dir) then
        found_in_dir_b = true
      end
    end
    assert_true(found_in_dir_b, "p on collapsed dir_b/ should place target.lua inside dir_b/, got: " .. vim.inspect(lines_after_p))

    tree.toggle()
  end)

  fs.delete(tmp_root, true)
  assert_true(ok_t, "state/reveal test failed: " .. tostring(err_t))
end)

test("linewise dd + p moves files and folders into a directory on :write", function()
  local fs = require("tree.integrations.fs")
  local tree = require("tree")

  for _, case in ipairs({
    { name = "move.lua", open = true },
    { name = "move.lua", open = false },
    { name = "move_dir", is_dir = true, open = true },
    { name = "move_dir", is_dir = true, open = false },
    { name = "move.lua", open = true, existing = true },
  }) do
    local root = fs.normalize_path(vim.fn.tempname())
    local target = root .. "/destination"
    local src = root .. "/" .. case.name
    local dst = target .. "/" .. case.name
    local suffix = case.is_dir and "/child.lua" or ""
    local buf
    local ok, err = pcall(function()
      assert_true(fs.mkdir_p(target))
      if case.existing then
        write_file(target .. "/existing.lua", "existing child")
      end
      if case.is_dir then
        assert_true(fs.mkdir_p(src))
      end
      write_file(src .. suffix, "move me")
      write_file(root .. "/z.lua", "stay here")
      tree.setup({ confirm = false })
      buf = tree.open(root)
      if case.open then
        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        tree.enter()
      end
      if case.existing then
        vim.api.nvim_win_set_cursor(0, { 4, 0 })
        vim.api.nvim_feedkeys("dd", "mx", false)
        vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        tree.paste()
      else
        vim.api.nvim_win_set_cursor(0, { 3, 0 })
        vim.api.nvim_feedkeys("ddk", "mx", false)
        tree.paste()
      end
      vim.cmd.write()
      assert_true(fs.is_file(dst .. suffix), "destination was not written: " .. dst .. suffix)
      assert_eq(read_file(dst .. suffix), "move me")
      assert_true(not fs.exists(src), "original path still exists: " .. src)
      assert_eq(read_file(root .. "/z.lua"), "stay here")
      local rows = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      assert_true(rows[2]:find("▾ destination/", 1, true) ~= nil, "destination must stay expanded after write")
      if case.existing then
        assert_eq(read_file(target .. "/existing.lua"), "existing child")
      end
    end)
    if buf and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    fs.delete(root, true)
    assert_true(ok, vim.inspect(case) .. ": " .. tostring(err))
  end
end)

print(string.format("\nSummary: %d passed, %d failed", passed, failed))
if failed > 0 then
  vim.cmd("cq!")
end
