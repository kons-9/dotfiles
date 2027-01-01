local M = {}

local DEFAULT_SPLIT_HEIGHT = 20
local DEFAULT_FLOAT_BORDER = "rounded"

---Check whether a buffer handle is valid.
---@param bufnr integer|nil
---@return boolean
function M.is_valid_buf(bufnr)
  return type(bufnr) == "number" and vim.api.nvim_buf_is_valid(bufnr)
end

---Check whether a window handle is valid.
---@param winid integer|nil
---@return boolean
function M.is_valid_win(winid)
  return type(winid) == "number" and vim.api.nvim_win_is_valid(winid)
end

---Return the terminal job/channel id attached to a buffer, if any.
---@param bufnr integer|nil
---@return integer|nil
function M.get_job_id(bufnr)
  if not M.is_valid_buf(bufnr) then
    return nil
  end
  local chan = vim.bo[bufnr].channel
  if type(chan) == "number" and chan > 0 then
    return chan
  end
  local ok, bjob = pcall(vim.api.nvim_buf_get_var, bufnr, "terminal_job_id")
  if ok and type(bjob) == "number" and bjob > 0 then
    return bjob
  end
  return nil
end

---Check whether a buffer is a valid terminal buffer with a running job.
---@param bufnr integer|nil
---@return boolean
function M.is_terminal_alive(bufnr)
  if not M.is_valid_buf(bufnr) then
    return false
  end
  if vim.bo[bufnr].buftype ~= "terminal" then
    return false
  end
  local job_id = M.get_job_id(bufnr)
  if not job_id then
    return false
  end
  local ok, res = pcall(vim.fn.jobwait, { job_id }, 0)
  return ok and type(res) == "table" and res[1] == -1
end

---Find all windows in the current tabpage displaying `bufnr`.
---@param bufnr integer|nil
---@return integer[]
function M.find_wins_for_buf(bufnr)
  local wins = {}
  if not M.is_valid_buf(bufnr) then
    return wins
  end
  for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(winid) and vim.api.nvim_win_get_buf(winid) == bufnr then
      wins[#wins + 1] = winid
    end
  end
  return wins
end

---Open a bottom split window displaying `bufnr`.
---@param bufnr integer
---@param opts? { height?: integer }
---@return integer winid
function M.open_split(bufnr, opts)
  opts = opts or {}
  local height = math.max(1, math.floor(opts.height or DEFAULT_SPLIT_HEIGHT))

  -- Set split height before attaching the terminal buffer to avoid a double PTY resize
  -- (which can crash ConPTY teardown on Windows Neovim when toggled rapidly).
  vim.cmd(("botright %dsplit"):format(height))
  local winid = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(winid, bufnr)
  return winid
end

---Open a centered floating window displaying `bufnr`.
---@param bufnr integer
---@param opts? { width?: integer, height?: integer, border?: string|table }
---@return integer winid
function M.open_float(bufnr, opts)
  opts = opts or {}
  local total_cols = vim.o.columns
  local total_lines = vim.o.lines

  local max_w = math.max(1, total_cols - 2)
  local max_h = math.max(1, total_lines - 4)

  local width = math.min(max_w, math.max(1, math.floor(opts.width or (total_cols * 0.8))))
  local height = math.min(max_h, math.max(1, math.floor(opts.height or (total_lines * 0.8))))
  local row = math.max(0, math.floor((total_lines - height) / 2) - 1)
  local col = math.max(0, math.floor((total_cols - width) / 2))

  local winid = vim.api.nvim_open_win(bufnr, true, {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = "minimal",
    border = opts.border or DEFAULT_FLOAT_BORDER,
  })
  return winid
end

---Open a window (split or float) for an existing buffer.
---@param bufnr integer
---@param opts? { layout?: "split"|"float", height?: integer, width?: integer, border?: string|table }
---@return integer winid
function M.open(bufnr, opts)
  opts = opts or {}
  if opts.layout == "float" then
    return M.open_float(bufnr, opts)
  end
  return M.open_split(bufnr, opts)
end

---Create a new terminal buffer, open a window for it, and launch its job.
---@param opts? { layout?: "split"|"float", height?: integer, width?: integer, border?: string|table, cmd?: string|string[], shell?: string }
---@return integer|nil bufnr
---@return integer|nil winid
---@return integer|nil job_id
---@return string|nil err
function M.create_terminal(opts)
  opts = opts or {}
  local bufnr = vim.api.nvim_create_buf(false, false)
  local winid = M.open(bufnr, opts)

  local cmd = opts.cmd
  if cmd == nil or cmd == "" then
    cmd = opts.shell or vim.o.shell
  end

  local ok, job_id = pcall(vim.fn.termopen, cmd)
  if not ok or type(job_id) ~= "number" or job_id <= 0 then
    M.close_win(winid)
    M.delete_buf(bufnr)
    return nil, nil, nil, ("failed to start terminal job: %s"):format(tostring(job_id))
  end

  -- Keep the terminal buffer alive in the background when its window is closed.
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].buflisted = false

  pcall(vim.cmd, "startinsert")
  return bufnr, winid, job_id, nil
end

---Count non-floating windows in the current tabpage.
---@return integer
local function count_normal_wins()
  local count = 0
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(w) then
      local cfg = vim.api.nvim_win_get_config(w)
      if cfg.relative == "" then
        count = count + 1
      end
    end
  end
  return count
end

---Safely close a window without failing on E444 when it is the last normal window.
---@param winid integer|nil
---@return boolean
function M.close_win(winid)
  if not M.is_valid_win(winid) then
    return false
  end

  local cfg = vim.api.nvim_win_get_config(winid)
  if cfg.relative ~= "" or count_normal_wins() > 1 then
    local ok = pcall(vim.api.nvim_win_close, winid, true)
    return ok
  end

  -- Last normal window: hide the terminal buffer by switching to another buffer.
  vim.api.nvim_set_current_win(winid)
  local alt = vim.fn.bufnr("#")
  if alt > 0 and M.is_valid_buf(alt) and vim.bo[alt].buftype ~= "terminal" then
    vim.api.nvim_win_set_buf(winid, alt)
  else
    vim.cmd("enew")
  end
  return true
end

---Force-delete a buffer if still valid.
---@param bufnr integer|nil
function M.delete_buf(bufnr)
  if M.is_valid_buf(bufnr) then
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end
end

return M
