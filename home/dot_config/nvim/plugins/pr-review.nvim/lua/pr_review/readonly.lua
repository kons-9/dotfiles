local core_pr = require("pr_review.core.pr")
local git = require("pr_review.integrations.git")

local M = {}

local autocmd_group = nil

---@param bufnr integer
---@param readonly boolean
function M.apply_buffer(bufnr, readonly)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if vim.b[bufnr].pr_review_base_buf then
    vim.bo[bufnr].readonly = true
    vim.bo[bufnr].modifiable = false
    return
  end
  vim.bo[bufnr].readonly = readonly
  vim.bo[bufnr].modifiable = not readonly
end

---@param session table
function M.sync_worktree_buffers(session)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) then
      local name = vim.api.nvim_buf_get_name(bufnr)
      if name ~= "" and git.path_in_dir(name, session.worktree_path) then
        vim.b[bufnr].pr_review_worktree = session.worktree_path
        M.apply_buffer(bufnr, session.readonly)
      end
    end
  end
end

---@param wt_path string
function M.wipe_worktree_buffers(wt_path)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      local name = vim.api.nvim_buf_get_name(bufnr)
      if name ~= "" and git.path_in_dir(name, wt_path) then
        pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
      end
    end
  end
end

function M.ensure_autocmds()
  if autocmd_group then
    return
  end

  autocmd_group = vim.api.nvim_create_augroup("PrReviewReadonly", { clear = true })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufEnter" }, {
    group = autocmd_group,
    callback = function(ev)
      if next(core_pr.get_active_worktrees()) == nil then
        return
      end
      if not vim.api.nvim_buf_is_valid(ev.buf) then
        return
      end
      if vim.bo[ev.buf].buftype ~= "" then
        return
      end
      local name = vim.api.nvim_buf_get_name(ev.buf)
      if name == "" or name:match("^%a[%w+.-]*://") then
        return
      end
      local session = core_pr.find_session_for_path(git.normalize_path(name))
      if not session then
        return
      end
      vim.b[ev.buf].pr_review_worktree = session.worktree_path
      if session.readonly then
        M.apply_buffer(ev.buf, true)
      end
    end,
  })
end

---Toggle read-only protection on the active PR review worktree.
---@param bufnr? integer
---@return boolean|nil readonly
function M.toggle(bufnr)
  local target_buf = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()
  local buf_name = vim.api.nvim_buf_is_valid(target_buf) and vim.api.nvim_buf_get_name(target_buf) or ""
  local session = (buf_name ~= "" and core_pr.find_session_for_path(git.normalize_path(buf_name)))
    or core_pr.get_current()

  if not session then
    vim.notify("pr-review: no active PR review worktree.", vim.log.levels.WARN)
    return nil
  end

  local is_readonly = core_pr.toggle_readonly(session)
  M.sync_worktree_buffers(session)

  local mode_label = is_readonly and "read-only (modifiable=false)" or "editable (modifiable=true)"
  vim.notify(
    string.format("pr-review: PR #%s worktree is now %s.", tostring(session.pr and session.pr.number or "?"), mode_label),
    vim.log.levels.INFO
  )
  return is_readonly
end

return M
