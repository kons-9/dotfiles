local core_pr = require("pr_review.core.pr")
local git = require("pr_review.integrations.git")
local readonly = require("pr_review.readonly")

local M = {}

---@param base_name string
---@return string
local function unique_virtual_buf_name(base_name)
  if vim.fn.bufnr(base_name) == -1 then
    return base_name
  end
  local idx = 2
  while vim.fn.bufnr(string.format("%s#%d", base_name, idx)) ~= -1 do
    idx = idx + 1
  end
  return string.format("%s#%d", base_name, idx)
end

---@param filename string
---@param lines string[]
---@param buf_name string
---@return integer bufnr
local function create_readonly_scratch_buf(filename, lines, buf_name)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].modifiable = true
  vim.bo[bufnr].readonly = false

  pcall(vim.api.nvim_buf_set_name, bufnr, unique_virtual_buf_name(buf_name))
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines or {})

  if filename and filename ~= "" then
    local ft = vim.filetype.match({ filename = filename, buf = bufnr })
    if ft and ft ~= "" then
      vim.bo[bufnr].filetype = ft
    end
  end

  vim.b[bufnr].pr_review_base_buf = true
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].readonly = true
  return bufnr
end

---Open side-by-side diff for a changed file entry:
---left = readonly `git show <base>:<path>`, right = worktree file (respecting readonly mode).
---@param entry table
---@param opts? { session?: table, readonly?: boolean, git_cmd?: string }
---@return table|nil view
---@return string|nil err
function M.open(entry, opts)
  opts = opts or {}
  if type(entry) ~= "table" or not entry.path then
    local err = "invalid changed file entry"
    vim.notify("pr-review: " .. err, vim.log.levels.ERROR)
    return nil, err
  end

  readonly.ensure_autocmds()

  local active = opts.session
    or (entry.abs_path and core_pr.find_session_for_path(git.normalize_path(entry.abs_path)))
    or core_pr.get_current()
  local repo_root = entry.repo_root or (active and active.repo_root)
  local base_ref = entry.base_ref or (active and active.base_ref)
  local is_readonly = opts.readonly ~= false
  if active and active.readonly ~= nil then
    is_readonly = active.readonly
  end

  local base_path = entry.old_path or entry.path
  local base_lines = {}
  if entry.status ~= "A" and repo_root and base_ref then
    local lines, show_err = git.show(repo_root, base_ref, base_path, { git_cmd = opts.git_cmd })
    if lines then
      base_lines = lines
    elseif show_err then
      vim.notify("pr-review: failed to load base file: " .. show_err, vim.log.levels.WARN)
    end
  end

  local short_base = base_ref and tostring(base_ref):sub(1, 8) or "base"
  local left_name = string.format("pr-review://base/%s/%s", short_base, base_path)
  local left_buf = create_readonly_scratch_buf(base_path, base_lines, left_name)

  vim.cmd("tabnew")
  local tab = vim.api.nvim_get_current_tabpage()
  local left_win = vim.api.nvim_get_current_win()
  local initial_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_win_set_buf(left_win, left_buf)
  if
    initial_buf ~= left_buf
    and vim.api.nvim_buf_is_valid(initial_buf)
    and vim.api.nvim_buf_get_name(initial_buf) == ""
    and not vim.bo[initial_buf].modified
  then
    pcall(vim.api.nvim_buf_delete, initial_buf, { force = true })
  end

  vim.cmd("rightbelow vsplit")
  local right_win = vim.api.nvim_get_current_win()
  local right_buf

  if entry.status == "D" or not entry.abs_path or not vim.uv.fs_stat(entry.abs_path) then
    local right_name = string.format("pr-review://deleted/%s", entry.path)
    right_buf = create_readonly_scratch_buf(entry.path, {}, right_name)
    vim.api.nvim_win_set_buf(right_win, right_buf)
  else
    vim.cmd.edit(vim.fn.fnameescape(entry.abs_path))
    right_buf = vim.api.nvim_get_current_buf()
    if active then
      vim.b[right_buf].pr_review_worktree = active.worktree_path
    end
    readonly.apply_buffer(right_buf, is_readonly)
  end

  vim.api.nvim_win_call(left_win, function()
    vim.cmd("diffthis")
  end)
  vim.api.nvim_win_call(right_win, function()
    vim.cmd("diffthis")
  end)
  vim.api.nvim_set_current_win(right_win)

  return {
    tab = tab,
    left_win = left_win,
    left_buf = left_buf,
    right_win = right_win,
    right_buf = right_buf,
  }, nil
end

return M
