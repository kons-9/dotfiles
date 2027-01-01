local M = {}
local review_session = require("agent_chat.core.review_session")

-- Remember the latest selected/created snapshot base per AgentChat session ID.
---@type table<string, { id: string, ref: string, label: string }>
local session_bases = {}

local function load_ai_review()
  local ok, mod = pcall(require, "ai_review")
  if ok and type(mod) == "table" then
    if type(mod.ensure_autocmds) == "function" then mod.ensure_autocmds() end
    return mod
  end
  return nil
end

function M.available()
  return load_ai_review() ~= nil or vim.fn.exists(":AiReview") == 2
end

local function repos_for_cwd(cwd)
  if type(cwd) ~= "string" or cwd == "" then return nil end
  local root = vim.fs.root(cwd, ".git")
  if not root then return nil end
  root = vim.fs.normalize(root, { expand_env = false })
  return { { name = vim.fs.basename(root), root = root } }
end

local function list_all_snapshots(mod, repos)
  local ok, snaps = pcall(mod.list_snapshots, repos and { repos = repos } or nil)
  return (ok and type(snaps) == "table") and snaps or {}
end

local function resolve_session_base(mod, repos, session_id, all_snaps)
  if type(session_id) ~= "string" or session_id == "" then return nil, all_snaps end
  if session_bases[session_id] then return session_bases[session_id], all_snaps end
  if not all_snaps then all_snaps = list_all_snapshots(mod, repos) end
  local own = review_session.filter_for_session(all_snaps, session_id)
  if #own > 0 then
    session_bases[session_id] = { id = own[1].id, ref = own[1].ref, label = own[1].label }
    return session_bases[session_id], all_snaps
  end
  return nil, all_snaps
end

--- Resolve the active base snapshot for a specific AgentChat session.
--- Falls back to the newest snapshot tagged with `session_id` in git refs,
--- or nil when this session has no recorded snapshot yet.
---@param session_id? string
---@param opts? { cwd?: string, repos?: table[] }
---@return { id: string, ref: string, label: string }?
function M.session_base(session_id, opts)
  if type(session_id) ~= "string" or session_id == "" then return nil end
  if session_bases[session_id] then return session_bases[session_id] end
  local mod = load_ai_review()
  if not mod then return nil end
  local repos = (opts and opts.repos) or repos_for_cwd(opts and opts.cwd)
  local base = resolve_session_base(mod, repos, session_id)
  return base
end

--- Set the comparison base for a specific AgentChat session.
---@param session_id string
---@param entry { id: string, ref: string, label?: string }
function M.set_session_base(session_id, entry)
  if type(session_id) ~= "string" or session_id == "" or type(entry) ~= "table" then return end
  session_bases[session_id] = {
    id = entry.id,
    ref = entry.ref or entry.id,
    label = entry.label or entry.id,
  }
end

--- Create a session-tagged shadow snapshot before an AgentChat turn starts.
---@param session_id? string
---@param prompt? string
---@param opts? { cwd?: string, repos?: table[] }
function M.snapshot_before_turn(session_id, prompt, opts)
  local mod = load_ai_review()
  if not mod or type(mod.create_snapshot) ~= "function" then return nil end

  local call_opts = {}
  local repos = (opts and opts.repos) or repos_for_cwd(opts and opts.cwd)
  if repos then call_opts.repos = repos end

  local label = review_session.label(session_id, prompt)
  local ok, snap = pcall(mod.create_snapshot, label, call_opts)
  if not ok or type(snap) ~= "table" then return nil end
  for _, res in pairs(snap.repos or {}) do
    if res.ok then
      if type(session_id) == "string" and session_id ~= "" then
        session_bases[session_id] = { id = snap.id, ref = snap.ref, label = snap.label }
      end
      return snap
    end
  end
  return nil
end

--- Collect paths changed between two snapshot refs in each repo via `git diff-tree`.
---@param repos table[]
---@param from_ref string
---@param to_ref string
---@return table<string, boolean>
local function diff_paths_between(repos, from_ref, to_ref)
  local changed = {}
  for _, repo in ipairs(repos or {}) do
    local res = vim.system(
      { "git", "-C", repo.root, "diff-tree", "--no-commit-id", "-r", "--name-only", "-z", from_ref, to_ref },
      { text = false }
    ):wait()
    if res.code == 0 and type(res.stdout) == "string" and res.stdout ~= "" then
      for path in res.stdout:gmatch("([^%z]+)") do
        if type(repo.name) == "string" and repo.name ~= "" then
          changed[repo.name .. "\n" .. path] = true
        else
          changed[path] = true
        end
      end
    end
  end
  return changed
end

local function normalize_base(base)
  if type(base) ~= "string" or base == "" then return nil end
  local ref = (base == "HEAD" or vim.startswith(base, "refs/")) and base
    or ("refs/worktree/ai-review/snapshots/" .. base)
  local id = base:match("^refs/worktree/ai%-review/snapshots/(.+)$") or base
  return { id = id, ref = ref, label = id }
end

local function change_key(change)
  if type(change.repo_name) == "string" and change.repo_name ~= "" then
    return change.repo_name .. "\n" .. (change.path or "")
  end
  return change.path
end

--- Check whether another session (or external snapshot) interfered after `base` was taken.
---@param session_id? string
---@param opts? { cwd?: string, repos?: table[], base?: string }
---@return { base: table?, interfering: table[], conflicting_files: table[], all_changes: table[] }
function M.detect_conflict(session_id, opts)
  opts = opts or {}
  local mod = load_ai_review()
  if not mod then return { interfering = {}, conflicting_files = {}, all_changes = {} } end

  local repos = opts.repos or repos_for_cwd(opts.cwd) or (mod.get_repos and mod.get_repos()) or {}
  local base = normalize_base(opts.base)
  local all_snaps
  if not base then
    base, all_snaps = resolve_session_base(mod, repos, session_id)
  end
  if not base then return { interfering = {}, conflicting_files = {}, all_changes = {} } end

  all_snaps = all_snaps or list_all_snapshots(mod, repos)
  local interfering = review_session.find_interfering(all_snaps, session_id, base.id)
  local all_changes = mod.get_changes({ repos = repos, base = base.ref })
  if #interfering == 0 or #all_changes == 0 then
    return { base = base, interfering = interfering, conflicting_files = {}, all_changes = all_changes }
  end

  local remaining = {}
  local remaining_count = 0
  for _, change in ipairs(all_changes) do
    local key = change_key(change)
    if key and not remaining[key] then
      remaining[key] = true
      remaining_count = remaining_count + 1
    end
  end

  local external_paths = {}
  local seen_refs = {}
  for _, other in ipairs(interfering) do
    local ref_key = other.ref or other.id
    if ref_key and not seen_refs[ref_key] then
      seen_refs[ref_key] = true
      for k, v in pairs(diff_paths_between(repos, base.ref, other.ref)) do
        external_paths[k] = v
        if remaining[k] then
          remaining[k] = nil
          remaining_count = remaining_count - 1
        end
      end
      if remaining_count == 0 then break end
    end
  end
  local conflicting_files = review_session.intersect_changes(all_changes, external_paths)
  return {
    base = base,
    interfering = interfering,
    conflicting_files = conflicting_files,
    all_changes = all_changes,
  }
end

--- Open the ai-review changes picker scoped to this session's base (when available).
---@param session_id? string
---@param opts? { cwd?: string, repos?: table[] }
function M.open_diff(session_id, opts)
  opts = opts or {}
  local mod = load_ai_review()
  if mod and type(mod.open) == "function" then
    local repos = opts.repos or repos_for_cwd(opts.cwd)
    local base = M.session_base(session_id, { cwd = opts.cwd, repos = repos })
    if base and type(mod.set_base) == "function" then
      mod.set_base(base.id)
    end
    mod.open({ repos = repos, base = base and base.ref or nil })
    return true
  end
  if vim.fn.exists(":AiReview") == 2 then
    vim.cmd.AiReview()
    return true
  end
  return false
end

--- Open a snapshot selector filtered to the current session (with HEAD & all snapshots option).
---@param session_id? string
---@param opts? { cwd?: string, repos?: table[] }
function M.open_snapshots(session_id, opts)
  opts = opts or {}
  local mod = load_ai_review()
  if not mod then
    if vim.fn.exists(":AiReviewSnapshots") == 2 then
      vim.cmd.AiReviewSnapshots()
      return true
    end
    return false
  end
  if type(session_id) ~= "string" or session_id == "" then
    mod.open_snapshots()
    return true
  end

  local repos = opts.repos or repos_for_cwd(opts.cwd)
  local all_snaps = list_all_snapshots(mod, repos)
  local own = review_session.filter_for_session(all_snaps, session_id)
  local current = resolve_session_base(mod, repos, session_id, all_snaps)
  local choices = {}
  for _, snap in ipairs(own) do
    choices[#choices + 1] = {
      id = snap.id, ref = snap.ref, label = snap.label,
      display = string.format("%s %s  %s", (current and current.id == snap.id) and "*" or " ", snap.id, snap.label),
    }
  end
  choices[#choices + 1] = { id = "HEAD", ref = "HEAD", label = "HEAD", display = "  HEAD (最新コミット)" }
  if #all_snaps > #own then
    choices[#choices + 1] = { all = true, display = string.format("  すべてのスナップショットを表示 (%d 件)", #all_snaps) }
  end

  vim.ui.select(choices, {
    prompt = "このセッションのスナップショット",
    format_item = function(item) return item.display end,
  }, function(choice)
    if not choice then return end
    if choice.all then
      mod.open_snapshots(repos and { repos = repos } or nil)
      return
    end
    M.set_session_base(session_id, choice)
    mod.set_base(choice.id)
    vim.notify("ai-review: このセッションのベースを " .. choice.id .. " に設定しました",
      vim.log.levels.INFO, { title = "AgentChat" })
  end)
  return true
end

local function undo_without_session(mod, repos, opts)
  if mod and type(mod.undo_all) == "function" then
    local ok, count, errs = mod.undo_all({ repos = repos, force = opts.force })
    if errs and errs[1] == "cancelled" then return true, "cancelled" end
    if ok then
      vim.notify(string.format("ai-review: %d ファイルを元に戻しました", count),
        vim.log.levels.INFO, { title = "AgentChat" })
      return true, "undone"
    end
    vim.notify(string.format("ai-review: %d ファイル復元（エラーあり）:\n%s", count, table.concat(errs or {}, "\n")),
      vim.log.levels.ERROR, { title = "AgentChat" })
    return true, "error"
  end
  if vim.fn.exists(":AiReviewUndoAll") == 2 then
    vim.cmd.AiReviewUndoAll()
    return true, "legacy"
  end
  return false
end

--- Undo changes for `session_id`, checking for interference from other sessions first.
--- When interference is detected, `on_conflict(lines, report)` is called (or the user is prompted)
--- so the AI can resolve the conflict instead of blindly overwriting another session's work.
---@param session_id? string
---@param opts? { cwd?: string, repos?: table[], base?: string, force?: boolean, on_conflict?: fun(lines: string[], report: table) }
---@return boolean handled, string? status
function M.undo_session(session_id, opts)
  opts = opts or {}
  local mod = load_ai_review()
  local repos = opts.repos or repos_for_cwd(opts.cwd)
  if (type(session_id) ~= "string" or session_id == "") and not opts.base then
    return undo_without_session(mod, repos, opts)
  end
  if not mod or type(mod.undo_all) ~= "function" then
    if vim.fn.exists(":AiReviewUndoAll") == 2 then
      vim.cmd.AiReviewUndoAll()
      return true, "legacy"
    end
    return false
  end

  local report = M.detect_conflict(session_id, { cwd = opts.cwd, repos = repos, base = opts.base })
  if not report.base then
    vim.notify("このセッションのスナップショットがまだありません", vim.log.levels.WARN, { title = "AgentChat" })
    return true, "no_snapshot"
  end
  if #report.all_changes == 0 then
    vim.notify("スナップショット " .. report.base.id .. " からの変更はありません", vim.log.levels.INFO, { title = "AgentChat" })
    return true, "no_changes"
  end

  local function perform_undo()
    -- Save a safety snapshot right before reverting so the user can recover if needed.
    pcall(mod.create_snapshot, review_session.label(session_id, "before-undo"), repos and { repos = repos } or nil)
    local ok, count, errs = mod.undo_all({
      repos = repos,
      base = report.base.ref,
      force = opts.force,
    })
    if errs and errs[1] == "cancelled" then return "cancelled" end
    if ok then
      vim.notify(string.format("ai-review: %d ファイルをスナップショット %s 時点へ戻しました", count, report.base.id),
        vim.log.levels.INFO, { title = "AgentChat" })
      return "undone"
    end
    vim.notify(string.format("ai-review: %d ファイル復元（エラーあり）:\n%s", count, table.concat(errs or {}, "\n")),
      vim.log.levels.ERROR, { title = "AgentChat" })
    return "error"
  end

  if #report.interfering > 0 then
    local prompt_lines = review_session.conflict_prompt({
      base_id = report.base.id,
      base_label = report.base.label,
      interfering = report.interfering,
      conflicting_files = report.conflicting_files,
      all_changes = report.all_changes,
    })
    if type(opts.on_conflict) == "function" then
      opts.on_conflict(prompt_lines, report)
      return true, "conflict"
    end
    vim.notify(
      string.format("ai-review: 別セッションの変更との競合（割り込み %d 件）を検知したため、自動 Undo を中止しました", #report.interfering),
      vim.log.levels.WARN,
      { title = "AgentChat" }
    )
    return true, "conflict"
  end

  return true, perform_undo()
end

return M
