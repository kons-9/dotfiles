local core_pr = require("pr_review.core.pr")
local git = require("pr_review.integrations.git")
local gh = require("pr_review.integrations.gh")
local workspace = require("pr_review.integrations.workspace")
local ui_picker = require("pr_review.picker")
local ui_diff = require("pr_review.diff")
local readonly = require("pr_review.readonly")

local M = {}

local DEFAULT_CONFIG = {
  readonly = true,
  worktree_root = nil,
  remote = "origin",
  gh_cmd = "gh",
  git_cmd = "git",
  picker = "auto",
}

local config = vim.deepcopy(DEFAULT_CONFIG)

---@return string
local function effective_worktree_root()
  if config.worktree_root and config.worktree_root ~= "" then
    return git.normalize_path(config.worktree_root)
  end
  return git.default_worktree_root()
end

---@param opts? table
---@return table
function M.setup(opts)
  config = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULT_CONFIG), opts or {})
  readonly.ensure_autocmds()
  return vim.deepcopy(config)
end

---@return table
function M.get_config()
  return vim.deepcopy(config)
end

---@return table|nil
function M.current()
  return core_pr.get_current()
end

---@return table|nil
function M.get_current()
  return core_pr.get_current()
end

---@return table<string, table>
function M.get_active_worktrees()
  return core_pr.get_active_worktrees()
end

---Resolve repositories from `workspace.nvim` when available, otherwise fallback
---to the current working directory's git root.
---@return { name: string, path: string }[]
function M.get_repos()
  return workspace.get_repos({ git_cmd = config.git_cmd })
end

---Open side-by-side diff for a changed file entry:
---left = readonly `git show <base>:<path>`, right = worktree file (readonly by default).
---@param entry table
---@param session? table
---@return table|nil view
---@return string|nil err
function M.open_diff(entry, session)
  return ui_diff.open(entry, {
    session = session,
    readonly = config.readonly,
    git_cmd = config.git_cmd,
  })
end

---Open the changed files picker for the active PR review session.
---@param session? table
function M.files(session)
  local active = session or core_pr.get_current()
  if not active then
    vim.notify("pr-review: no active PR review session. Run :PrReview first.", vim.log.levels.WARN)
    return
  end

  local pr = active.pr or {}
  local title = string.format(
    "PR #%s (%s): %s",
    tostring(pr.number or "?"),
    active.repo_name or "repo",
    pr.title or ""
  )

  ui_picker.pick_files(active.files or {}, {
    title = title,
    picker = config.picker,
  }, function(entry)
    M.open_diff(entry, active)
  end)
end

---Resolve a PR via `gh pr view` (or accept a pre-populated `pr_info` table),
---expand its detached worktree, and open the changed files picker.
---@param pr_ref? string|number|table
---@param repo_root? string
---@param opts? { open_picker?: boolean, local_only?: boolean, worktree_root?: string }
---@return table|nil session
---@return string|nil err
function M.open(pr_ref, repo_root, opts)
  opts = opts or {}
  readonly.ensure_autocmds()

  local root, root_err = workspace.resolve_repo_root(repo_root, { git_cmd = config.git_cmd })
  if not root then
    vim.notify("pr-review: " .. tostring(root_err), vim.log.levels.ERROR)
    return nil, root_err
  end

  local pr_info
  if type(pr_ref) == "table" then
    local normalized, norm_err = core_pr.normalize_pr(pr_ref)
    if not normalized then
      vim.notify("pr-review: " .. tostring(norm_err), vim.log.levels.ERROR)
      return nil, norm_err
    end
    pr_info = normalized
  else
    local viewed, view_err = gh.view_pr(pr_ref, { cwd = root, gh_cmd = config.gh_cmd })
    if not viewed then
      vim.notify("pr-review: " .. tostring(view_err), vim.log.levels.ERROR)
      return nil, view_err
    end
    pr_info = viewed
  end

  local expanded, expand_err = git.expand(root, pr_info, {
    worktree_root = opts.worktree_root or effective_worktree_root(),
    remote = config.remote,
    local_only = opts.local_only,
    git_cmd = config.git_cmd,
    resolved_root = true,
  })
  if not expanded then
    vim.notify("pr-review: " .. tostring(expand_err), vim.log.levels.ERROR)
    return nil, expand_err
  end

  local base_ref = expanded.base_oid or pr_info.baseRefOid or pr_info.base_ref or pr_info.baseRefName
  if not base_ref or base_ref == "" then
    local err = "unable to determine PR base ref"
    vim.notify("pr-review: " .. err, vim.log.levels.ERROR)
    return nil, err
  end

  local files, diff_err = git.diff(root, base_ref, expanded.head_oid, {
    worktree_path = expanded.worktree_path,
    git_cmd = config.git_cmd,
    resolved_root = true,
  })
  if not files then
    vim.notify("pr-review: " .. tostring(diff_err), vim.log.levels.ERROR)
    return nil, diff_err
  end

  local session = core_pr.set_session(core_pr.new_session({
    repo_root = root,
    repo_name = expanded.repo_name,
    worktree_path = expanded.worktree_path,
    pr = pr_info,
    base_ref = base_ref,
    head_ref = expanded.head_oid,
    files = files,
    readonly = config.readonly,
    reused = expanded.reused,
  }))

  readonly.sync_worktree_buffers(session)

  if opts.open_picker ~= false then
    M.files(session)
  end

  return session, nil
end

---Gather open PRs across all workspace repositories (or cwd git repo) and let
---the user select one to open.
---@param opts? { state?: string, limit?: number, open_picker?: boolean, sync?: boolean, on_done?: fun(prs: table[]) }
---@return table[]|nil prs
function M.list(opts)
  opts = opts or {}
  local repos = M.get_repos()
  if #repos == 0 then
    vim.notify("pr-review: no git repositories found.", vim.log.levels.WARN)
    return {}
  end

  local function finish(all_prs, errors)
    if #all_prs == 0 then
      if #errors > 0 then
        vim.notify("pr-review: failed to list PRs:\n" .. table.concat(errors, "\n"), vim.log.levels.ERROR)
      else
        vim.notify("pr-review: no open pull requests found.", vim.log.levels.INFO)
      end
      if type(opts.on_done) == "function" then
        opts.on_done({})
      end
      return {}
    end

    if #errors > 0 then
      vim.notify("pr-review: partial PR list warnings:\n" .. table.concat(errors, "\n"), vim.log.levels.WARN)
    end

    if opts.open_picker ~= false then
      ui_picker.pick_prs(all_prs, {
        title = "Open Pull Requests",
        picker = config.picker,
      }, function(selected)
        M.open(selected.number, selected.repo_root)
      end)
    end

    if type(opts.on_done) == "function" then
      opts.on_done(all_prs)
    end
    return all_prs
  end

  local use_async = opts.sync ~= true
    and opts.open_picker ~= false
    and type(gh.list_prs_async) == "function"

  if use_async then
    local results_by_idx = {}
    local errors_by_idx = {}
    local pending = #repos

    for idx, repo in ipairs(repos) do
      gh.list_prs_async(repo.path, {
        gh_cmd = config.gh_cmd,
        state = opts.state or "open",
        limit = opts.limit,
      }, function(prs, err)
        if prs then
          for _, pr in ipairs(prs) do
            pr.repo_root = repo.path
            pr.repo_name = repo.name
          end
          results_by_idx[idx] = prs
        elseif err then
          errors_by_idx[idx] = string.format("%s: %s", repo.name, err)
        end

        pending = pending - 1
        if pending == 0 then
          local all_prs = {}
          local errors = {}
          for i = 1, #repos do
            local repo_prs = results_by_idx[i]
            if repo_prs then
              for _, pr in ipairs(repo_prs) do
                table.insert(all_prs, pr)
              end
            end
            if errors_by_idx[i] then
              table.insert(errors, errors_by_idx[i])
            end
          end
          finish(all_prs, errors)
        end
      end)
    end
    return nil
  end

  local all_prs = {}
  local errors = {}

  for _, repo in ipairs(repos) do
    local prs, err = gh.list_prs({
      cwd = repo.path,
      gh_cmd = config.gh_cmd,
      state = opts.state or "open",
      limit = opts.limit,
    })
    if prs then
      for _, pr in ipairs(prs) do
        pr.repo_root = repo.path
        pr.repo_name = repo.name
        table.insert(all_prs, pr)
      end
    elseif err then
      table.insert(errors, string.format("%s: %s", repo.name, err))
    end
  end

  return finish(all_prs, errors)
end

---Post a comment on the active (or specified) PR via `gh pr comment`.
---@param body? string
---@param opts? { pr_ref?: string|number, repo_root?: string }
---@return boolean|nil ok
---@return string|nil err
function M.comment(body, opts)
  opts = opts or {}
  local active = core_pr.get_current()
  local repo_root = opts.repo_root or (active and active.repo_root)
  if not repo_root then
    local root, err = workspace.resolve_repo_root(nil, { git_cmd = config.git_cmd })
    if not root then
      vim.notify("pr-review: " .. tostring(err), vim.log.levels.ERROR)
      return false, err
    end
    repo_root = root
  end

  local pr_ref = opts.pr_ref or (active and active.pr and active.pr.number)

  local function submit(text)
    if not text or text:gsub("%s+", "") == "" then
      return false, "comment cancelled or empty"
    end
    local ok, err = gh.comment(pr_ref, text, { cwd = repo_root, gh_cmd = config.gh_cmd })
    if not ok then
      vim.notify("pr-review: " .. tostring(err), vim.log.levels.ERROR)
      return false, err
    end
    vim.notify(string.format("pr-review: posted comment to PR #%s.", tostring(pr_ref or "current")), vim.log.levels.INFO)
    return true, nil
  end

  if body ~= nil and body ~= "" then
    return submit(body)
  end

  vim.ui.input({ prompt = string.format("PR #%s comment: ", tostring(pr_ref or "current")) }, function(input)
    if input and input ~= "" then
      submit(input)
    end
  end)
  return nil, nil
end

---Toggle read-only protection on the active PR review worktree.
---@param bufnr? integer
---@return boolean|nil readonly
function M.toggle_readonly(bufnr)
  return readonly.toggle(bufnr)
end

---Clean up a PR review worktree via `git worktree remove --force`.
---@param wt_path? string
---@return boolean ok
---@return string|nil err
function M.cleanup(wt_path)
  local normalized_arg = (wt_path and wt_path ~= "") and git.normalize_path(wt_path) or nil
  local target_path, session = core_pr.resolve_cleanup_target(normalized_arg)

  if not target_path or target_path == "" then
    local err = "no active PR review worktree to clean up"
    vim.notify("pr-review: " .. err, vim.log.levels.WARN)
    return false, err
  end

  readonly.wipe_worktree_buffers(target_path)

  local ok, err = git.cleanup(target_path, {
    repo_root = session and session.repo_root,
    git_cmd = config.git_cmd,
  })
  if not ok then
    vim.notify("pr-review: cleanup failed: " .. tostring(err), vim.log.levels.ERROR)
    return false, err
  end

  core_pr.remove_session(target_path)

  vim.notify("pr-review: removed worktree " .. target_path, vim.log.levels.INFO)
  return true, nil
end

return M
