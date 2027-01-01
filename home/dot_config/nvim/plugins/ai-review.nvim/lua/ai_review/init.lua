-- Thin public facade wiring core, integrations, UI, and Neovim layers.

local core_snapshot = require("ai_review.core.snapshot")
local core_changes = require("ai_review.core.changes")
local core_undo = require("ai_review.core.undo")

local git = require("ai_review.integrations.git")
local workspace = require("ai_review.integrations.workspace")

local autocmds = require("ai_review.autocmds")
local fs = require("ai_review.fs")

local _ui_diff = nil
local _ui_picker = nil

local function get_ui_diff()
  if not _ui_diff then
    _ui_diff = require("ai_review.diff")
  end
  return _ui_diff
end

local function get_ui_picker()
  if not _ui_picker then
    _ui_picker = require("ai_review.picker")
  end
  return _ui_picker
end

local M = {}

M.config = {
  auto_refresh = true,
  diff_layout = "tab",
  picker_keys = {},
}

---@return { auto_refresh: boolean, on_workspace_changed: fun() }
local function autocmd_opts()
  return {
    auto_refresh = M.config.auto_refresh,
    on_workspace_changed = function()
      core_snapshot.reset_base()
    end,
  }
end

--- Ensure default autocmds are registered (idempotent).
function M.ensure_autocmds()
  autocmds.ensure(autocmd_opts())
end

--- Configure ai-review.nvim.
---@param opts? { auto_refresh?: boolean, diff_layout?: "tab"|"split", picker_keys?: table }
function M.setup(opts)
  if type(opts) == "table" then
    M.config = vim.tbl_deep_extend("force", M.config, opts)
  end
  autocmds.configure(autocmd_opts())
end

--- Get target git repositories via workspace.nvim or cwd git root fallback.
---@return { name: string, root: string }[]
function M.get_repos()
  return workspace.get_repos()
end

---@param opts? { repos?: table[] }
---@return table[]
local function resolve_repos(opts)
  if opts and opts.repos then
    return opts.repos
  end
  return M.get_repos()
end

--- Resolve concrete `(base_ref, base_oid)` for a single repository.
---@param repo_root string
---@param base_ref? string
---@return string, string
local function resolve_repo_base(repo_root, base_ref)
  local target = base_ref or M.get_base()
  local target_oid = git.rev_parse(repo_root, target)
  local head_oid = (not target_oid and target ~= "HEAD") and git.rev_parse(repo_root, "HEAD") or nil
  return core_snapshot.resolve_repo_base_ref(target, target_oid, head_oid)
end

--- Create a shadow snapshot across all target repositories using a shared ID.
---@param label? string
---@param opts? { repos?: table[], id?: string }
---@return { id: string, ref: string, label: string, repos: table<string, { ok: boolean, commit?: string, tree?: string, err?: string }> }
function M.create_snapshot(label, opts)
  opts = opts or {}
  local repos = resolve_repos(opts)
  local id = opts.id or core_snapshot.generate_id({ entropy = vim.uv.hrtime() })
  local snap_label = (label and label ~= "") and label or ("snapshot " .. id)
  local ref = core_snapshot.make_ref(id)

  local results = {}
  local any_ok = false

  for _, repo in ipairs(repos) do
    local tree_oid, tree_err = git.build_worktree_tree(repo.root, "ai-review-index")
    if not tree_oid then
      results[repo.root] = { ok = false, err = tree_err }
    else
      local commit_oid, commit_err = git.commit_tree(repo.root, tree_oid, snap_label)
      if not commit_oid then
        results[repo.root] = { ok = false, tree = tree_oid, err = commit_err }
      else
        local ref_ok, ref_err = git.update_ref(repo.root, ref, commit_oid)
        if not ref_ok then
          results[repo.root] = {
            ok = false,
            tree = tree_oid,
            commit = commit_oid,
            err = "git update-ref failed: " .. tostring(ref_err),
          }
        else
          local latest_ok = git.symbolic_ref_set(repo.root, core_snapshot.LATEST_REF, ref)
          if not latest_ok then
            git.update_ref(repo.root, core_snapshot.LATEST_REF, commit_oid)
          end
          results[repo.root] = {
            ok = true,
            tree = tree_oid,
            commit = commit_oid,
          }
          any_ok = true
        end
      end
    end
  end

  if any_ok then
    core_snapshot.set_selected_base(ref)
    autocmds.emit_updated()
  end

  return {
    id = id,
    ref = ref,
    label = snap_label,
    repos = results,
  }
end

--- List snapshots aggregated across all target repositories, newest first.
---@param opts? { repos?: table[] }
---@return { id: string, ref: string, label: string, created_at: string, repos: table<string, string>, repo_count: integer }[]
function M.list_snapshots(opts)
  local repos = resolve_repos(opts)
  local outputs = {}
  for _, repo in ipairs(repos) do
    outputs[#outputs + 1] = {
      repo_root = repo.root,
      stdout = git.for_each_ref(repo.root, core_snapshot.REF_PREFIX),
    }
  end
  return core_snapshot.aggregate_snapshots(outputs)
end

--- Set the active comparison base ("HEAD", snapshot ID, full ref, or nil/"latest" for auto).
---@param id_or_head? string
function M.set_base(id_or_head)
  core_snapshot.set_selected_base(id_or_head)
  autocmds.emit_updated()
end

--- Get the active comparison base ref.
--- Defaults to the newest latest snapshot across target repos if present, else "HEAD".
---@param opts? { repos?: table[] }
---@return string
function M.get_base(opts)
  local selected = core_snapshot.get_selected_base()
  if selected then
    return core_snapshot.resolve_active_base({ selected_base = selected })
  end

  local repos = resolve_repos(opts)
  local latest_refs = {}
  local any_latest = false
  for _, repo in ipairs(repos) do
    local sym = git.symbolic_ref_read(repo.root, core_snapshot.LATEST_REF)
    local sym_exists = sym ~= nil and git.ref_exists(repo.root, sym)
    local latest_exists = (not sym_exists) and git.ref_exists(repo.root, core_snapshot.LATEST_REF) or false
    latest_refs[#latest_refs + 1] = {
      sym_target = sym,
      sym_exists = sym_exists,
      latest_exists = latest_exists,
    }
    if sym_exists or latest_exists then
      any_latest = true
    end
  end

  if any_latest then
    return core_snapshot.resolve_active_base({ latest_refs = latest_refs })
  end

  local snaps = M.list_snapshots({ repos = repos })
  return core_snapshot.resolve_active_base({
    latest_refs = latest_refs,
    snapshots = snaps,
  })
end

--- Return human-friendly info about the active base (or `opts.base` when explicitly provided).
---@param opts? { repos?: table[], base?: string }
---@return { ref: string, id: string, label: string }
function M.get_base_info(opts)
  local repos = resolve_repos(opts)
  local explicit = opts and opts.base and core_snapshot.normalize_base(opts.base) or nil
  local ref = explicit or M.get_base({ repos = repos })
  local snaps = core_snapshot.parse_ref(ref) and M.list_snapshots({ repos = repos }) or nil
  return core_snapshot.build_base_info(ref, snaps)
end

--- Enumerate all worktree changes across target repositories against the active base ref.
--- Never mutates the user's real git index.
---@param opts? { repos?: table[], base?: string }
---@return table[]
function M.get_changes(opts)
  opts = opts or {}
  local repos = resolve_repos(opts)
  local base_ref = (opts.base and core_snapshot.normalize_base(opts.base)) or M.get_base({ repos = repos })
  local changes = {}

  for _, repo in ipairs(repos) do
    local worktree_tree = git.build_worktree_tree(repo.root, "ai-review-diff-index")
    if worktree_tree then
      local effective_base_ref, base_oid = resolve_repo_base(repo.root, base_ref)
      local ns_res = git.diff_tree_name_status(repo.root, base_oid, worktree_tree)
      local num_res = git.diff_tree_numstat(repo.root, base_oid, worktree_tree)

      if ns_res.ok then
        local repo_changes = core_changes.build_repo_changes(
          repo,
          ns_res.stdout,
          num_res.ok and num_res.stdout or "",
          effective_base_ref
        )
        for _, item in ipairs(repo_changes) do
          if core_changes.has_reviewed(item) then
            item.reviewed = core_changes.is_reviewed(item, fs.compute_change_hash(item))
          else
            item.reviewed = false
          end
          changes[#changes + 1] = item
        end
      end
    end
  end

  return core_changes.sort_changes(changes)
end

--- Open a side-by-side diff for a change.
---@param change table
---@param opts? { layout?: "tab"|"split" }
---@return { left_buf: integer, right_buf: integer, left_win: integer, right_win: integer }
function M.open_diff(change, opts)
  opts = opts or {}
  return get_ui_diff().open_diff(change, {
    layout = opts.layout or M.config.diff_layout or "tab",
    resolve_base = resolve_repo_base,
  })
end

--- Toggle reviewed state for a change item.
---@param change table
---@return boolean new_state
function M.toggle_reviewed(change)
  local new_state = core_changes.toggle_reviewed(change, fs.compute_change_hash(change))
  autocmds.emit_updated()
  return new_state
end

--- Clear all reviewed markers.
function M.clear_reviewed()
  core_changes.clear_reviewed()
  autocmds.emit_updated()
end

--- Execute a single calculated undo step.
---@param step table
---@return boolean, string?
local function execute_undo_step(step)
  if step.action == "unlink" then
    local ok, err = fs.unlink_file(step.abs_path)
    if not ok then
      return false, err
    end
    fs.wipe_buffers(step.abs_path)
  elseif step.action == "restore" then
    local base_ref = step.base or resolve_repo_base(step.repo_root)
    local bytes, show_err = git.show_bytes(step.repo_root, base_ref, step.path)
    if bytes == nil then
      return false, "failed to read base content: " .. tostring(show_err)
    end
    local write_ok, write_err = fs.write_file_bytes(step.abs_path, bytes)
    if not write_ok then
      return false, "failed to restore file: " .. tostring(write_err)
    end
    fs.reload_buffers(step.abs_path)
  else
    return false, "unsupported undo action: " .. tostring(step.action)
  end

  core_changes.unmark_reviewed(step.change)
  return true, nil
end

--- Undo a single changed file back to the base ref without mutating the user's git index.
---@param change table
---@param opts? { silent?: boolean }
---@return boolean, string?
function M.undo_file(change, opts)
  opts = opts or {}
  local step, plan_err = core_undo.plan_file(change)
  if not step then
    return false, plan_err
  end

  local ok, exec_err = execute_undo_step(step)
  if not ok then
    return false, exec_err
  end

  if not opts.silent then
    autocmds.emit_updated()
  end

  return true, nil
end

--- Plan and execute undo steps for a list of changes.
---@param changes table[]
---@param format_err fun(change: table?, path: string?, err: any): string
---@return boolean, integer, string[]
local function run_undo_plan(changes, format_err)
  local plan = core_undo.plan_changes(changes)
  local restored = 0
  local errors = {}

  for _, bad in ipairs(plan.invalid) do
    errors[#errors + 1] = format_err(bad.change, bad.change and bad.change.path, bad.err)
  end

  for _, step in ipairs(plan.steps) do
    local ok, err = execute_undo_step(step)
    if ok then
      restored = restored + 1
    else
      errors[#errors + 1] = format_err(step.change, step.path, err)
    end
  end

  autocmds.emit_updated()
  return #errors == 0, restored, errors
end

--- Undo all changes in a single repository.
---@param repo_root string
---@param opts? { force?: boolean, base?: string }
---@return boolean, integer, string[]
function M.undo_repo(repo_root, opts)
  opts = opts or {}
  local norm_root = core_changes.normalize_path(repo_root)
  local repo = {
    name = vim.fs.basename(norm_root),
    root = norm_root,
  }
  local changes = M.get_changes({
    repos = { repo },
    base = opts.base,
  })

  if #changes == 0 then
    return true, 0, {}
  end

  local msg = string.format("Undo %d change(s) in repo '%s'?", #changes, repo.name)
  if not get_ui_picker().confirm(msg, opts) then
    return false, 0, { "cancelled" }
  end

  return run_undo_plan(changes, function(_change, path, err)
    return string.format("%s: %s", tostring(path), tostring(err))
  end)
end

--- Undo all changes across all repositories in the current workspace.
---@param opts? { force?: boolean, repos?: table[], base?: string }
---@return boolean, integer, string[]
function M.undo_all(opts)
  opts = opts or {}
  local changes = M.get_changes({
    repos = opts.repos,
    base = opts.base,
  })

  if #changes == 0 then
    return true, 0, {}
  end

  local msg = string.format("Undo all %d change(s) across workspace?", #changes)
  if not get_ui_picker().confirm(msg, opts) then
    return false, 0, { "cancelled" }
  end

  return run_undo_plan(changes, function(change, path, err)
    return string.format("[%s] %s: %s", tostring(change and change.repo_name), tostring(path), tostring(err))
  end)
end

local function make_picker_handlers()
  return {
    get_changes = M.get_changes,
    get_base_info = M.get_base_info,
    get_unified_diff = function(change)
      return get_ui_diff().get_unified_diff(change, resolve_repo_base)
    end,
    get_unified_diff_async = function(change, cb)
      return get_ui_diff().get_unified_diff_async(change, resolve_repo_base, cb)
    end,
    open_diff = function(change)
      return M.open_diff(change)
    end,
    undo_file = function(change)
      return M.undo_file(change)
    end,
    toggle_reviewed = M.toggle_reviewed,
    list_snapshots = M.list_snapshots,
    get_base = M.get_base,
    set_base = M.set_base,
  }
end

--- Open the changes picker.
---@param opts? { repos?: table[], base?: string, picker_keys?: table }
function M.open(opts)
  local picker_opts = vim.tbl_extend("keep", opts or {}, {
    picker_keys = M.config.picker_keys,
  })
  get_ui_picker().open(picker_opts, make_picker_handlers())
end

--- Open the snapshot base picker.
---@param opts? { repos?: table[] }
function M.open_snapshots(opts)
  get_ui_picker().open_snapshots(opts, make_picker_handlers())
end

--- Undo the change corresponding to the current buffer.
function M.undo_current_file()
  local change = get_ui_diff().find_change_for_buf(M.get_changes())
  if not change then
    vim.notify("ai-review: Current buffer has no tracked change against active base", vim.log.levels.WARN)
    return false
  end
  local ok, err = M.undo_file(change)
  if ok then
    vim.notify(string.format("ai-review: Undid [%s] %s", change.repo_name, change.path), vim.log.levels.INFO)
    return true
  end
  vim.notify("ai-review: Undo failed: " .. tostring(err), vim.log.levels.ERROR)
  return false
end

--- Toggle reviewed state for the change corresponding to the current buffer.
function M.toggle_reviewed_current_file()
  local change = get_ui_diff().find_change_for_buf(M.get_changes())
  if not change then
    vim.notify("ai-review: Current buffer has no tracked change against active base", vim.log.levels.WARN)
    return nil
  end
  local state = M.toggle_reviewed(change)
  vim.notify(
    string.format("ai-review: %s [%s] %s", state and "[x]" or "[ ]", change.repo_name, change.path),
    vim.log.levels.INFO
  )
  return state
end

return M
