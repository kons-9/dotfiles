-- nvim --headless -u NONE -i NONE -l test/agent_chat_ai_review.lua
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local api = vim.api
vim.o.columns, vim.o.lines = 92, 32

-- Load standalone ai-review.nvim alongside agent-chat.nvim
local config = vim.env.CHAT_BRIDGE_TEST_CONFIG or vim.fs.joinpath(test.root, "home", "dot_config", "nvim")
local ai_review_dir = vim.fs.joinpath(config, "plugins", "ai-review.nvim")
assert(vim.uv.fs_stat(vim.fs.joinpath(ai_review_dir, "lua", "ai_review", "init.lua")),
  "ai-review.nvim not found: " .. ai_review_dir)
vim.opt.rtp:prepend(ai_review_dir)

local tmp = vim.fs.normalize(vim.fn.tempname() .. "_ac_aireview")
local repo = tmp .. "/repo"
vim.fn.mkdir(repo, "p")

local function git(args)
  local res = vim.system(vim.list_extend({ "git", "-C", repo }, args), { text = true }):wait()
  assert(res.code == 0, "git failed: " .. tostring(res.stderr))
  return res.stdout
end

local function write(path, content)
  local f = assert(io.open(path, "wb"))
  f:write(content)
  f:close()
end

local function read(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a")
  f:close()
  return s
end

local ok, err = xpcall(function()
  git({ "init", "-b", "main" })
  git({ "config", "user.name", "Test" })
  git({ "config", "user.email", "test@local" })
  write(repo .. "/app.lua", "return 1\n")
  write(repo .. "/shared.lua", "return 'base'\n")
  git({ "add", "app.lua", "shared.lua" })
  git({ "commit", "-m", "initial" })

  -- User already has an uncommitted edit before asking the AI.
  write(repo .. "/app.lua", "return 2\n")

  local requests = {}
  package.loaded["agent_chat.integrations.broker_client"] = {
    subscribe = function() return function() end end,
    request = function(method, params, cb)
      requests[#requests + 1] = { method = method, params = params, reply = cb }
    end,
  }
  test.setup_buffer_keymaps()
  local ui = require("agent_chat")
  local ai_review = require("ai_review")
  local integration = require("agent_chat.integrations.ai_review")
  local review_session = require("agent_chat.core.review_session")
  local actions = require("agent_chat.ui.actions")
  local repos = { { name = "repo", root = repo } }

  -- 1. Session A sends a prompt -> tagged snapshot recorded for Session A.
  local session_a = { id = "session-aaaa-1111", backend = "pi", cwd = repo, messages = {}, permissions = {}, busy = false }
  ui.open(session_a)
  api.nvim_set_current_line("refactor app.lua")
  api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
  assert(#requests == 1 and requests[1].method == "send")
  requests[1].reply("stop")
  api.nvim_buf_set_lines(api.nvim_get_current_buf(), 0, -1, false, { "" })

  local base_a = integration.session_base(session_a.id, { repos = repos })
  assert(base_a, "Session A must have its own snapshot base")
  assert(review_session.parse_tag(base_a.label) == review_session.tag(session_a.id),
    "snapshot label must carry Session A tag: " .. base_a.label)

  -- Simulate AI A editing app.lua and adding a file (no interference yet).
  write(repo .. "/app.lua", "return 999\n")
  write(repo .. "/ai_added.lua", "return 'ai'\n")

  -- Undo for Session A with no interference -> succeeds and restores pre-turn state (return 2).
  local handled, status = integration.undo_session(session_a.id, { repos = repos, force = true })
  assert(handled and status == "undone", "expected clean undo, got: " .. tostring(status))
  assert(read(repo .. "/app.lua") == "return 2\n", "app.lua should be restored to Session A pre-turn state")
  assert(vim.uv.fs_stat(repo .. "/ai_added.lua") == nil, "ai_added.lua should be removed")

  -- 2. Conflict scenario: Session A starts a turn, then Session B intervenes on shared.lua.
  api.nvim_set_current_line("edit shared from A")
  api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
  requests[#requests].reply("stop")
  api.nvim_buf_set_lines(api.nvim_get_current_buf(), 0, -1, false, { "" })
  local base_a2 = integration.session_base(session_a.id, { repos = repos })
  assert(base_a2 and base_a2.id ~= base_a.id)

  -- Session A edits shared.lua
  write(repo .. "/shared.lua", "return 'from-A'\n")

  -- Wait >=1s or ensure distinct snapshot IDs; snapshot.generate_id mixes hrtime+seq so IDs differ,
  -- and sorting is lexicographical on YYYYMMDD-HHMMSS-<4hex>. Sleep 1.1s so Session B's timestamp > Session A's.
  vim.wait(1100, function() return false end)

  -- Session B opens and sends a prompt in the same repo, then edits shared.lua too.
  local session_b = { id = "session-bbbb-2222", backend = "pi", cwd = repo, messages = {}, permissions = {}, busy = false }
  ui.open(session_b)
  api.nvim_set_current_line("edit shared from B")
  api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
  requests[#requests].reply("stop")
  api.nvim_buf_set_lines(api.nvim_get_current_buf(), 0, -1, false, { "" })
  local base_b = integration.session_base(session_b.id, { repos = repos })
  assert(base_b and base_b.id > base_a2.id, "Session B snapshot must be newer than Session A snapshot")
  assert(review_session.parse_tag(base_b.label) == review_session.tag(session_b.id))
  write(repo .. "/shared.lua", "return 'from-A-and-B'\n")

  -- Switch back to Session A: its base is still base_a2, not Session B's base_b.
  ui.open(session_a)
  assert(integration.session_base(session_a.id, { repos = repos }).id == base_a2.id,
    "Session A base must remain isolated from Session B")

  -- Calling review_undo_all on Session A detects conflict and puts the AI resolution prompt into the draft.
  local select_prompt
  vim.ui.select = function(items, opts, done)
    select_prompt = opts.prompt
    done(items[1]) -- Choose "AI に競合解消の修正指示を下書きへ入れる（推奨）"
  end
  actions.review_undo_all()

  assert(select_prompt and select_prompt:find("競合", 1, true), "expected conflict prompt, got: " .. tostring(select_prompt))
  -- Worktree file must NOT have been overwritten!
  assert(read(repo .. "/shared.lua") == "return 'from-A-and-B'\n", "conflicting undo must not overwrite worktree")

  -- Draft composer now contains the conflict resolution prompt for the AI.
  local composer_lines = api.nvim_buf_get_lines(api.nvim_get_current_buf(), 0, -1, false)
  local draft = table.concat(composer_lines, "\n")
  assert(draft:find("競合を検知", 1, true), draft)
  assert(draft:find(base_a2.id, 1, true), draft)
  assert(draft:find(base_b.id, 1, true), draft)
  assert(draft:find("shared.lua", 1, true), draft)

  -- Same-second parallel snapshot detection & repo-namespaced conflict matching
  local same_second = {
    { id = "20250101-120000-0001", label = "[s:other-sess] from B" },
    { id = "20250101-120000-ffff", label = "[s:" .. review_session.tag(session_a.id) .. "] from A" },
  }
  local found = review_session.find_interfering(same_second, session_a.id, "20250101-120000-ffff")
  assert(#found == 1 and found[1].id == "20250101-120000-0001", "same-second parallel snapshot must be detected")

  local namespaced = review_session.intersect_changes(
    { { repo_name = "repo_b", path = "shared.lua", status = "M" } },
    { ["repo_a\nshared.lua"] = true }
  )
  assert(#namespaced == 0, "different repo_name must not collide on identical relative path")

  -- Bare snapshot ID normalization in detect_conflict + WARN notification when on_conflict is nil
  local conflict_warns = {}
  local orig_notify = vim.notify
  vim.notify = function(msg, level)
    if level == vim.log.levels.WARN then conflict_warns[#conflict_warns + 1] = tostring(msg) end
  end
  local bare_report = integration.detect_conflict(session_a.id, { repos = repos, base = base_a2.id })
  assert(bare_report.base and bare_report.base.ref == "refs/worktree/ai-review/snapshots/" .. base_a2.id)
  assert(#bare_report.interfering >= 1 and #bare_report.conflicting_files >= 1)
  local h2, s2 = integration.undo_session(session_a.id, { repos = repos, base = base_a2.id })
  vim.notify = orig_notify
  assert(h2 and s2 == "conflict", "expected conflict status without on_conflict")
  assert(#conflict_warns >= 1 and conflict_warns[1]:find("競合", 1, true), "expected WARN notification when on_conflict is nil")

  -- Opt-out flag disables automatic snapshot.
  vim.g.agent_chat_auto_snapshot = false
  local count_before = #ai_review.list_snapshots({ repos = repos })
  api.nvim_buf_set_lines(api.nvim_get_current_buf(), 0, -1, false, { "no snapshot prompt" })
  api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
  assert(#ai_review.list_snapshots({ repos = repos }) == count_before,
    "auto snapshot must be skipped when agent_chat_auto_snapshot = false")
  vim.g.agent_chat_auto_snapshot = nil

  assert(ui.hide_live())
end, debug.traceback)

vim.fn.delete(tmp, "rf")
if not ok then
  io.stderr:write(tostring(err) .. "\n")
  vim.cmd("cquit 1")
end
print("AgentChat + ai-review session isolation & AI conflict-resolution flow passed")
