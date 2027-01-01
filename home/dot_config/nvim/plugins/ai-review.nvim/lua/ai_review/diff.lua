-- Side-by-side diff view UI (left readonly scratch buffer, right editable real buffer)
-- and unified diff preview generation.

local core_changes = require("ai_review.core.changes")
local core_snapshot = require("ai_review.core.snapshot")
local git = require("ai_review.integrations.git")
local fs = require("ai_review.fs")

local M = {}

--- Create a unique readable buffer name for a readonly scratch buffer.
---@param prefix string
---@param change table
---@return string
local function make_scratch_name(prefix, change)
  local base_name = string.format("ai-review://%s/%s/%s", change.repo_name, prefix, change.path)
  local candidate = base_name
  local idx = 1
  while vim.fn.bufnr(candidate) ~= -1 do
    idx = idx + 1
    candidate = string.format("%s#%d", base_name, idx)
  end
  return candidate
end

--- Create a readonly scratch buffer populated with `lines`.
---@param change table
---@param prefix string
---@param lines string[]
---@return integer
local function create_readonly_scratch_buf(change, prefix, lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = true

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  local ft = vim.filetype.match({ filename = change.path, buf = buf })
  if ft and ft ~= "" then
    vim.bo[buf].filetype = ft
  end

  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  pcall(vim.api.nvim_buf_set_name, buf, make_scratch_name(prefix, change))
  vim.b[buf].ai_review_change = change
  return buf
end

--- Format unified diff lines from base and current raw bytes.
---@param change table
---@param base_bytes string
---@param current_bytes string
---@return string[]
local function format_unified_diff(change, base_bytes, current_bytes)
  if base_bytes:find("\0", 1, true) or current_bytes:find("\0", 1, true) then
    return {
      string.format("--- a/%s", change.path),
      string.format("+++ b/%s", change.path),
      "Binary files differ",
    }
  end

  local a_text = base_bytes:gsub("\r\n", "\n")
  local b_text = current_bytes:gsub("\r\n", "\n")

  local patch = vim.diff(a_text, b_text, {
    result_type = "unified",
    ctxlen = 3,
  })

  local lines = {
    string.format("--- %s", change.status == "A" and "/dev/null" or ("a/" .. change.path)),
    string.format("+++ %s", change.status == "D" and "/dev/null" or ("b/" .. change.path)),
  }

  if type(patch) == "string" and patch ~= "" then
    for _, l in ipairs(core_changes.bytes_to_lines(patch)) do
      lines[#lines + 1] = l
    end
  end

  return lines
end

--- Compute unified diff lines for a change (used by picker preview).
---@param change table
---@param resolve_base? fun(repo_root: string): string
---@return string[]
function M.get_unified_diff(change, resolve_base)
  local base_ref = change.base or (resolve_base and resolve_base(change.repo_root)) or "HEAD"
  local base_bytes = ""
  if change.status ~= "A" and base_ref ~= core_snapshot.EMPTY_TREE_OID then
    local raw = git.show_bytes(change.repo_root, base_ref, change.path)
    base_bytes = raw or ""
  end

  local current_bytes = ""
  if change.status ~= "D" then
    local raw = fs.read_file_bytes(change.abs_path)
    current_bytes = raw or ""
  end

  return format_unified_diff(change, base_bytes, current_bytes)
end

--- Compute unified diff lines for a change asynchronously (used by picker preview).
---@param change table
---@param resolve_base? fun(repo_root: string): string
---@param cb fun(lines: string[])
function M.get_unified_diff_async(change, resolve_base, cb)
  local base_ref = change.base or (resolve_base and resolve_base(change.repo_root)) or "HEAD"

  local current_bytes = ""
  if change.status ~= "D" then
    local raw = fs.read_file_bytes(change.abs_path)
    current_bytes = raw or ""
  end

  if change.status == "A" or base_ref == core_snapshot.EMPTY_TREE_OID then
    cb(format_unified_diff(change, "", current_bytes))
    return
  end

  git.show_bytes_async(change.repo_root, base_ref, change.path, function(raw)
    cb(format_unified_diff(change, raw or "", current_bytes))
  end)
end

--- Open a side-by-side diff for a change:
--- left = readonly scratch buffer with base content (empty for status "A"),
--- right = real editable file buffer (LSP / completion enabled), both in diff mode.
---@param change table
---@param opts? { layout?: "tab"|"split", resolve_base?: fun(repo_root: string): string }
---@return { left_buf: integer, right_buf: integer, left_win: integer, right_win: integer }
function M.open_diff(change, opts)
  opts = opts or {}
  local layout = opts.layout or "tab"
  local base_ref = change.base or (opts.resolve_base and opts.resolve_base(change.repo_root)) or "HEAD"

  local base_lines = {}
  if change.status ~= "A" and base_ref ~= core_snapshot.EMPTY_TREE_OID then
    local bytes = git.show_bytes(change.repo_root, base_ref, change.path)
    base_lines = core_changes.bytes_to_lines(bytes)
  end

  if layout == "split" then
    vim.cmd("new")
  else
    vim.cmd.tabnew()
  end

  local left_win = vim.api.nvim_get_current_win()
  local initial_buf = vim.api.nvim_get_current_buf()
  local short_base = core_snapshot.short_base_name(base_ref)
  local left_buf = create_readonly_scratch_buf(change, short_base, base_lines)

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

  if change.status == "D" and not vim.uv.fs_stat(change.abs_path) then
    right_buf = create_readonly_scratch_buf(change, "deleted", {})
    vim.api.nvim_win_set_buf(right_win, right_buf)
  else
    vim.cmd.edit(vim.fn.fnameescape(change.abs_path))
    right_buf = vim.api.nvim_get_current_buf()
    vim.b[right_buf].ai_review_change = change
  end

  vim.api.nvim_win_call(left_win, function()
    vim.cmd.diffthis()
  end)
  vim.api.nvim_win_call(right_win, function()
    vim.cmd.diffthis()
  end)

  vim.api.nvim_set_current_win(right_win)

  return {
    left_buf = left_buf,
    right_buf = right_buf,
    left_win = left_win,
    right_win = right_win,
  }
end

--- Find the change entry associated with a buffer (defaults to current buffer).
---@param changes table[]
---@param buf? integer
---@return table?
function M.find_change_for_buf(changes, buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local tagged = vim.b[buf].ai_review_change
  local target_abs = nil
  if tagged and tagged.abs_path then
    target_abs = core_changes.normalize_path(tagged.abs_path)
  else
    local name = vim.api.nvim_buf_get_name(buf)
    if name and name ~= "" then
      target_abs = core_changes.normalize_path(vim.fn.fnamemodify(name, ":p"))
    end
  end

  if not target_abs then
    return nil
  end

  local target_key = fs.path_key(target_abs)
  for _, c in ipairs(changes) do
    if fs.path_key(c.abs_path) == target_key then
      return c
    end
  end

  return nil
end

return M
