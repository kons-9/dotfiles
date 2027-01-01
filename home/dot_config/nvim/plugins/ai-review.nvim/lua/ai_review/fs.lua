-- Neovim worktree filesystem I/O and buffer reload/wipe helpers.

local core_changes = require("ai_review.core.changes")

local M = {}

local is_win = vim.fn.has("win32") == 1

---@param path string
---@return string
function M.path_key(path)
  local norm = core_changes.normalize_path(path)
  return is_win and norm:lower() or norm
end

--- Read exact raw bytes of a file from disk.
---@param abs_path string
---@return string?, string?
function M.read_file_bytes(abs_path)
  local fd, err = vim.uv.fs_open(abs_path, "r", 438)
  if not fd then
    return nil, err
  end
  local stat, stat_err = vim.uv.fs_fstat(fd)
  if not stat then
    vim.uv.fs_close(fd)
    return nil, stat_err
  end
  local data, read_err = vim.uv.fs_read(fd, stat.size, 0)
  vim.uv.fs_close(fd)
  if not data then
    return nil, read_err
  end
  return data, nil
end

--- Write exact raw bytes to a file on disk, creating parent directories if needed.
---@param abs_path string
---@param bytes string
---@return boolean, string?
function M.write_file_bytes(abs_path, bytes)
  local parent = vim.fs.dirname(abs_path)
  if parent and parent ~= "" then
    vim.fn.mkdir(parent, "p")
  end
  local fd, err = vim.uv.fs_open(abs_path, "w", 438)
  if not fd then
    return false, err
  end
  local ok, write_err = vim.uv.fs_write(fd, bytes, 0)
  vim.uv.fs_close(fd)
  if not ok then
    return false, write_err
  end
  return true, nil
end

--- Unlink a file from disk if it exists.
---@param abs_path string
---@return boolean, string?
function M.unlink_file(abs_path)
  local stat = vim.uv.fs_stat(abs_path)
  if stat then
    local ok, err = vim.uv.fs_unlink(abs_path)
    if not ok then
      return false, "failed to delete file: " .. tostring(err)
    end
  end
  return true, nil
end

--- Compute a content hash for a change using current on-disk file contents.
---@param change table
---@return string
function M.compute_change_hash(change)
  local stat = vim.uv.fs_stat(change.abs_path)
  local bytes = nil
  if stat and stat.type == "file" then
    bytes = M.read_file_bytes(change.abs_path)
  end
  return core_changes.make_content_hash(change, bytes, vim.fn.sha256)
end

--- Find all open buffers whose path matches `abs_path`.
---@param abs_path string
---@return integer[]
function M.find_buffers_for_path(abs_path)
  local target = M.path_key(abs_path)
  local matches = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) then
      local name = vim.api.nvim_buf_get_name(buf)
      if name and name ~= "" then
        local full = vim.fn.fnamemodify(name, ":p")
        if M.path_key(full) == target then
          matches[#matches + 1] = buf
        end
      end
    end
  end
  return matches
end

--- Wipe open buffers referencing a deleted file.
---@param abs_path string
function M.wipe_buffers(abs_path)
  for _, buf in ipairs(M.find_buffers_for_path(abs_path)) do
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

--- Reload open buffers referencing a restored file.
---@param abs_path string
function M.reload_buffers(abs_path)
  pcall(vim.cmd, "silent! checktime")
  for _, buf in ipairs(M.find_buffers_for_path(abs_path)) do
    if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf) then
      pcall(vim.api.nvim_buf_call, buf, function()
        vim.cmd("silent! edit!")
      end)
    end
  end
end

return M
