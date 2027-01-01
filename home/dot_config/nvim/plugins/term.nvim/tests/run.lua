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

local function assert_ne(actual, unexpected, msg)
  if actual == unexpected then
    error(
      ("%s\n  unexpected: %s"):format(msg or "assert_ne failed", vim.inspect(unexpected)),
      2
    )
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg or "assert_true failed", 2)
  end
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

local orig_notify = vim.notify
local notifications = {}
vim.notify = function(msg, level)
  notifications[#notifications + 1] = { msg = msg, level = level }
end

local function stop_job_gracefully(job_id)
  if job_id and job_id > 0 then
    pcall(vim.fn.chansend, job_id, "exit\r\n")
  end
end

local function stop_all_managed_jobs(term, window)
  term.close_all()
  local entries = term.list()
  for _, entry in ipairs(entries) do
    if window.is_terminal_alive(entry.bufnr) then
      stop_job_gracefully(window.get_job_id(entry.bufnr))
    end
  end
  vim.wait(2000, function()
    for _, entry in ipairs(entries) do
      if window.is_terminal_alive(entry.bufnr) then
        return false
      end
    end
    return true
  end, 20)
  for _, entry in ipairs(entries) do
    if not window.is_terminal_alive(entry.bufnr) then
      window.delete_buf(entry.bufnr)
    end
  end
end

local function run_all()
  -- 1. Core state registry tests in complete isolation (zero outer helper dependency).
  test("core/state works in isolation without loading window or facade", function()
    local State = require("term.core.state")
    assert_eq(package.loaded["term.window"], nil, "core must not load term.window")
    assert_eq(package.loaded["term"], nil, "core must not load facade term")

    local reg = State.new()
    assert_eq(#reg:list(), 0, "new registry should be empty")
    assert_eq(reg:get_last_active(), nil, "last active should be nil initially")

    local e1 = reg:add({ bufnr = 10, height = 20, layout = "split" })
    assert_eq(e1.id, 1, "auto-assigned id should start at 1")
    assert_eq(e1.name, "term-1", "default name should be term-1")
    assert_eq(e1.bufnr, 10)
    assert_eq(e1.height, 20)
    assert_eq(e1.layout, "split")

    local e2 = reg:add({ id = 3, name = "build", bufnr = 20, height = 15, layout = "float", cmd = { "echo", "hi" } })
    assert_eq(e2.id, 3)
    assert_eq(e2.name, "build")
    assert_eq(e2.layout, "float")
    assert_eq(e2.cmd[1], "echo")
    e2.cmd[1] = "mutated"
    assert_eq(reg:get(3).cmd[1], "echo", "mutating returned cmd table must not corrupt registry")

    local e3 = reg:add({ name = "auto-next", bufnr = 30 })
    assert_eq(e3.id, 4, "next auto id should advance past explicit id 3")
    assert_eq(e3.layout, "split", "invalid/missing layout should default to split")

    -- Lookup by id, name, bufnr
    assert_eq(reg:get(1).name, "term-1")
    assert_eq(reg:get("build").id, 3)
    assert_eq(reg:get_by_id(3).bufnr, 20)
    assert_eq(reg:get_by_name("build").bufnr, 20)
    assert_eq(reg:get_by_bufnr(30).id, 4)
    assert_eq(reg:get(999), nil)

    -- Defensive copy check
    local snap = reg:get(1)
    snap.name = "mutated"
    assert_eq(reg:get(1).name, "term-1", "mutating returned copy must not corrupt registry")

    -- Update & clear_bufnr
    local updated = reg:update("build", { name = "runner", height = 12 })
    assert_eq(updated.name, "runner")
    assert_eq(updated.height, 12)
    assert_eq(reg:get_by_name("build"), nil, "old name index should be removed on rename")
    assert_eq(reg:get_by_name("runner").id, 3)

    local cleared = reg:clear_bufnr(3)
    assert_eq(cleared.bufnr, nil)
    assert_eq(reg:get(3).bufnr, nil)

    -- Last active tracking & removal fallback
    assert_true(reg:set_last_active(3), "set_last_active should succeed for existing id")
    assert_eq(reg:get_last_active().id, 3)
    assert_eq(reg:set_last_active(999), false, "set_last_active should fail for unknown id")

    local removed = reg:remove("runner")
    assert_eq(removed.id, 3)
    assert_eq(reg:get(3), nil)
    assert_eq(reg:get_last_active().id, 4, "removing active entry should fall back to last remaining entry")

    -- List preserves insertion order
    local items = reg:list()
    assert_eq(#items, 2)
    assert_eq(items[1].id, 1)
    assert_eq(items[2].id, 4)

    reg:clear()
    assert_eq(#reg:list(), 0)
    assert_eq(reg:get_last_active(), nil)
  end)

  -- Source plugin/term.lua explicitly (-u NONE does not auto-source plugin/).
  vim.cmd("runtime plugin/term.lua")

  local term = require("term")
  local window = require("term.window")

  term.setup({
    height = 10,
    float_border = "rounded",
  })

  -- 2. Command registration
  test("plugin/term.lua registers :TermToggle, :TermToggleAll, and :TermFloat", function()
    local cmds = vim.api.nvim_get_commands({})
    assert_true(cmds.TermToggle ~= nil, ":TermToggle should be defined")
    assert_true(cmds.TermToggleAll ~= nil, ":TermToggleAll should be defined")
    assert_true(cmds.TermFloat ~= nil, ":TermFloat should be defined")
  end)

  -- 3. Toggle open / close / reopen reusing living buffer
  test("toggle() opens split, closes window keeping buffer alive, and reuses buffer on reopen", function()
    local initial_wins = #vim.api.nvim_tabpage_list_wins(0)

    local entry1, win1 = term.toggle({ size = 8 })
    assert_true(entry1 ~= nil, "toggle() should return an entry")
    assert_true(window.is_valid_win(win1), "toggle() should open a valid window")
    assert_true(window.is_terminal_alive(entry1.bufnr), "terminal buffer should be alive")
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins + 1, "split should add one window")
    assert_eq(vim.api.nvim_win_get_buf(win1), entry1.bufnr)
    assert_eq(vim.api.nvim_win_get_height(win1), 8, "split height should match requested size")

    local first_bufnr = entry1.bufnr

    -- Toggle again -> closes window, buffer stays alive
    local entry_closed, win_closed = term.toggle()
    assert_eq(win_closed, nil, "closing toggle should return nil winid")
    assert_eq(entry_closed.bufnr, first_bufnr)
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins, "window should be closed")
    assert_true(window.is_terminal_alive(first_bufnr), "terminal buffer must remain alive while hidden")

    -- Toggle a third time -> reopens reusing the exact same living buffer
    local entry_reopened, win_reopened = term.toggle()
    assert_true(window.is_valid_win(win_reopened), "reopen should create a valid window")
    assert_eq(entry_reopened.bufnr, first_bufnr, "reopen must reuse living terminal buffer")
    assert_eq(vim.api.nvim_win_get_buf(win_reopened), first_bufnr)

    stop_all_managed_jobs(term, window)
  end)

  -- 4. Exited terminal gets replaced with a new buffer on reopen
  test("toggle() creates a new terminal buffer when previous job has exited", function()
    local entry1, win1 = term.toggle({ id = 10, size = 6 })
    assert_true(window.is_valid_win(win1))
    local old_bufnr = entry1.bufnr
    local old_job = window.get_job_id(old_bufnr)
    assert_true(old_job ~= nil and old_job > 0)

    -- Close the window, then exit the shell so the terminal job terminates
    term.toggle({ id = 10 })
    stop_job_gracefully(old_job)
    local exited = vim.wait(2000, function()
      return not window.is_terminal_alive(old_bufnr)
    end, 20)
    assert_true(exited, "exited shell should transition to not alive")

    -- Reopen -> must launch a brand new living terminal buffer
    local entry2, win2 = term.toggle({ id = 10, size = 6 })
    assert_true(window.is_valid_win(win2))
    assert_ne(entry2.bufnr, old_bufnr, "reopen after exit should create a new buffer")
    assert_true(window.is_terminal_alive(entry2.bufnr), "new terminal buffer should be alive")

    stop_all_managed_jobs(term, window)
  end)

  -- 5. Float layout and toggle_all() closing multiple open terminal windows
  test("toggle_all() closes multiple open terminal windows and reopens last active", function()
    local initial_wins = #vim.api.nvim_tabpage_list_wins(0)

    local e1, w1 = term.toggle({ id = 1, size = 6, layout = "split" })
    local e2, w2 = term.toggle({ id = 2, size = 6, layout = "split" })
    local ef, wf = term.toggle({ layout = "float" })

    assert_true(window.is_valid_win(w1))
    assert_true(window.is_valid_win(w2))
    assert_true(window.is_valid_win(wf))
    assert_eq(vim.api.nvim_win_get_config(wf).relative, "editor", "float window should be editor-relative")
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins + 3, "all 3 terminal windows should be open")

    -- toggle_all() closes all 3 open managed terminal windows
    term.toggle_all()
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins, "toggle_all() must close all open terminal windows")
    assert_true(window.is_terminal_alive(e1.bufnr), "term 1 should remain alive")
    assert_true(window.is_terminal_alive(e2.bufnr), "term 2 should remain alive")
    assert_true(window.is_terminal_alive(ef.bufnr), "float term should remain alive")

    -- toggle_all() again reopens the last active terminal (the float) reusing its buffer
    local reopened, reopened_win = term.toggle_all()
    assert_true(reopened ~= nil, "toggle_all() should reopen last active terminal")
    assert_true(window.is_valid_win(reopened_win))
    assert_eq(reopened.id, ef.id, "reopened terminal should be the last active one")
    assert_eq(reopened.bufnr, ef.bufnr, "reopened terminal should reuse living buffer")
    assert_eq(vim.api.nvim_win_get_config(reopened_win).relative, "editor")

    stop_all_managed_jobs(term, window)
  end)

  -- 6. User commands execute cleanly
  test(":TermToggle, :TermFloat, and :TermToggleAll execute cleanly", function()
    local initial_wins = #vim.api.nvim_tabpage_list_wins(0)

    vim.cmd("TermToggle 7")
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins + 1, ":TermToggle 7 should open a split")
    assert_eq(vim.api.nvim_win_get_height(vim.api.nvim_get_current_win()), 7)

    vim.cmd("TermFloat")
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins + 2, ":TermFloat should open a float")
    assert_eq(vim.api.nvim_win_get_config(vim.api.nvim_get_current_win()).relative, "editor")

    vim.cmd("TermToggleAll")
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins, ":TermToggleAll should close all terminal windows")

    -- Verify :TermFloat [cmd] opens a float running the specified command and close_all() closes it
    local quick_cmd = vim.fn.has("win32") == 1 and "cmd /c echo ok" or "sh -c 'echo ok'"
    vim.cmd("TermFloat " .. quick_cmd)
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins + 1, ":TermFloat <cmd> should open a float window")
    assert_eq(vim.api.nvim_win_get_config(vim.api.nvim_get_current_win()).relative, "editor")
    local closed = term.close_all()
    assert_eq(closed, 1, "close_all() should close the open float terminal window")
    assert_eq(#vim.api.nvim_tabpage_list_wins(0), initial_wins)

    -- Verify dead float command terminal is reopened with its stored cmd by toggle_all()
    local cmd_entry, cmd_win = term.toggle({ layout = "float", cmd = quick_cmd })
    assert_true(window.is_valid_win(cmd_win))
    assert_eq(cmd_entry.cmd, quick_cmd, "entry should store cmd")
    local cmd_buf1 = cmd_entry.bufnr
    vim.wait(2000, function()
      return not window.is_terminal_alive(cmd_buf1)
    end, 20)
    term.toggle_all()
    local reopened_cmd, reopened_cmd_win = term.toggle_all()
    assert_true(reopened_cmd ~= nil, "toggle_all() should reopen exited command terminal")
    assert_true(window.is_valid_win(reopened_cmd_win))
    assert_eq(reopened_cmd.id, cmd_entry.id)
    assert_eq(reopened_cmd.cmd, quick_cmd, "reopened command terminal must retain cmd")
    assert_ne(reopened_cmd.bufnr, cmd_buf1, "dead command terminal should launch a fresh buffer")

    stop_all_managed_jobs(term, window)
  end)
end

local ok, top_err = pcall(run_all)

vim.notify = orig_notify

if not ok then
  print("FATAL: " .. tostring(top_err))
  vim.cmd("cquit 1")
end

print(("Summary: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end
