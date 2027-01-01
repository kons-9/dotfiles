local M = {}

local NS = vim.api.nvim_create_namespace("startup")

local WIN_OPT_KEYS = {
  "number",
  "relativenumber",
  "signcolumn",
  "foldcolumn",
  "wrap",
  "list",
  "colorcolumn",
}

-- Saved per-window options so leaving the dashboard restores the user's UI settings.
local saved_win_opts = {}
local reopening_win = {}
local buffer_states = {}

local function setup_highlights()
  vim.api.nvim_set_hl(0, "StartupHeader", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "StartupSection", { link = "Statement", default = true })
  vim.api.nvim_set_hl(0, "StartupKey", { link = "Number", default = true })
  vim.api.nvim_set_hl(0, "StartupLabel", { link = "Normal", default = true })
  vim.api.nvim_set_hl(0, "StartupPath", { link = "Normal", default = true })
end

setup_highlights()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("StartupHighlights", { clear = true }),
  callback = setup_highlights,
})

local function snapshot_win_opts(win)
  if saved_win_opts[win] then
    return
  end
  local snap = {}
  for _, key in ipairs(WIN_OPT_KEYS) do
    snap[key] = vim.wo[win][key]
  end
  saved_win_opts[win] = snap
end

local function restore_win_opts(win)
  if reopening_win[win] then
    return
  end
  local snap = saved_win_opts[win]
  if not snap then
    return
  end
  saved_win_opts[win] = nil
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  for _, key in ipairs(WIN_OPT_KEYS) do
    pcall(function()
      vim.wo[win][key] = snap[key]
    end)
  end
end

local function apply_dashboard_win_opts(win)
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].wrap = false
  vim.wo[win].list = false
  vim.wo[win].colorcolumn = ""
end

function M.is_empty_unnamed_buf(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  if vim.api.nvim_buf_get_name(buf) ~= "" then
    return false
  end
  if vim.bo[buf].buftype ~= "" or vim.bo[buf].modified then
    return false
  end
  if vim.api.nvim_buf_line_count(buf) ~= 1 then
    return false
  end
  return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
end

local function normalize_ex_cmd(cmd)
  local trimmed = cmd:match("^%s*(.-)%s*$")
  local stripped = trimmed:gsub("^<[Cc][Mm][Dd]>", ""):gsub("^:", "")
  stripped = stripped:gsub("<[Cc][Rr]>$", "")
  return stripped:match("^%s*(.-)%s*$")
end

local function execute_item(buf, item)
  local action = item.action
  local ok, err = pcall(function()
    if type(action) == "function" then
      action()
    elseif type(action) == "table" and action.type == "open_file" and type(action.path) == "string" then
      vim.cmd("edit " .. vim.fn.fnameescape(action.path))
    elseif type(action) == "string" then
      local ex = normalize_ex_cmd(action)
      if ex ~= "" then
        vim.cmd(ex)
      end
    end
  end)

  if not ok then
    vim.notify("startup: " .. tostring(err), vim.log.levels.ERROR)
    return
  end

  if vim.api.nvim_buf_is_valid(buf) and #vim.fn.win_findbuf(buf) == 0 then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
end

local function set_item_cursor(state, target_win, row)
  if not row or not state.lines[row] or not vim.api.nvim_win_is_valid(target_win) then
    return
  end
  local col = math.min(2, #state.lines[row])
  pcall(vim.api.nvim_win_set_cursor, target_win, { row, col })
end

local function move_item(state, delta)
  local item_rows = state.item_rows
  if #item_rows == 0 then
    return
  end
  local cur_win = vim.api.nvim_get_current_win()
  local cur_row = vim.api.nvim_win_get_cursor(cur_win)[1]
  local idx = 1
  for i, r in ipairs(item_rows) do
    if r == cur_row then
      idx = i
      break
    elseif r > cur_row then
      idx = delta > 0 and (i - 1) or i
      break
    else
      idx = i
    end
  end
  local next_idx = math.max(1, math.min(#item_rows, idx + delta))
  set_item_cursor(state, cur_win, item_rows[next_idx])
end

local function snap_to_nearest_item(state, target_win)
  local item_rows = state.item_rows
  if #item_rows == 0 or not vim.api.nvim_win_is_valid(target_win) then
    return
  end
  local cur_row = vim.api.nvim_win_get_cursor(target_win)[1]
  if state.line_items[cur_row] then
    return
  end
  local best = item_rows[1]
  local best_dist = math.abs(cur_row - best)
  for i = 2, #item_rows do
    local d = math.abs(cur_row - item_rows[i])
    if d < best_dist then
      best = item_rows[i]
      best_dist = d
    end
  end
  set_item_cursor(state, target_win, best)
end

function M.move_next(buf)
  local state = buffer_states[buf or vim.api.nvim_get_current_buf()]
  if state then
    move_item(state, 1)
  end
end

function M.move_prev(buf)
  local state = buffer_states[buf or vim.api.nvim_get_current_buf()]
  if state then
    move_item(state, -1)
  end
end

function M.move_first(buf)
  local state = buffer_states[buf or vim.api.nvim_get_current_buf()]
  if state and #state.item_rows > 0 then
    set_item_cursor(state, vim.api.nvim_get_current_win(), state.item_rows[1])
  end
end

function M.move_last(buf)
  local state = buffer_states[buf or vim.api.nvim_get_current_buf()]
  if state and #state.item_rows > 0 then
    set_item_cursor(state, vim.api.nvim_get_current_win(), state.item_rows[#state.item_rows])
  end
end

function M.activate(buf)
  local target_buf = buf or vim.api.nvim_get_current_buf()
  local state = buffer_states[target_buf]
  if not state then
    return
  end
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local item = state.line_items[row]
  if item then
    execute_item(target_buf, item)
  end
end

--- Opt-in binding of model item shortcut keys (e.g. actions and MRU keys) on a startup buffer.
---@param buf? integer
function M.bind_item_keys(buf)
  local target_buf = buf or vim.api.nvim_get_current_buf()
  local state = buffer_states[target_buf]
  if not state or not vim.api.nvim_buf_is_valid(target_buf) then
    return
  end
  for key, item in pairs(state.keymaps) do
    vim.keymap.set("n", key, function()
      execute_item(target_buf, item)
    end, {
      buffer = target_buf,
      nowait = true,
      silent = true,
      desc = item.label or ("Startup: " .. key),
    })
  end
end

--- Render a layout model into a readonly scratch dashboard buffer.
---@param model { lines: string[], keymaps: table<string, { action: any, label: string, line: integer }>, highlights: table[] }
---@param opts? { win?: integer }
---@return integer buf
function M.render(model, opts)
  setup_highlights()

  local win = (opts and opts.win) or vim.api.nvim_get_current_win()
  local prev_buf = vim.api.nvim_win_get_buf(win)
  local prev_was_empty = M.is_empty_unnamed_buf(prev_buf)

  snapshot_win_opts(win)

  local buf = vim.api.nvim_create_buf(false, true)
  local lines = model.lines or {}

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  for _, hl in ipairs(model.highlights or {}) do
    local line_text = lines[hl.line + 1]
    if line_text then
      local col_start = math.max(0, math.min(hl.col_start or 0, #line_text))
      local col_end = math.max(col_start, math.min(hl.col_end or #line_text, #line_text))
      if col_end > col_start then
        vim.api.nvim_buf_set_extmark(buf, NS, hl.line, col_start, {
          end_col = col_end,
          hl_group = hl.hl_group,
        })
      end
    end
  end

  local line_items = {}
  local item_rows = {}
  local first_item_line = nil
  local keymaps = model.keymaps or {}

  for _, item in pairs(keymaps) do
    if item.line then
      if not line_items[item.line] then
        table.insert(item_rows, item.line)
      end
      line_items[item.line] = item
      if not first_item_line or item.line < first_item_line then
        first_item_line = item.line
      end
    end
  end

  table.sort(item_rows)

  local state = {
    lines = lines,
    keymaps = keymaps,
    line_items = line_items,
    item_rows = item_rows,
  }
  buffer_states[buf] = state

  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buflisted = false
  vim.bo[buf].swapfile = false
  vim.bo[buf].undofile = false
  vim.bo[buf].modifiable = false

  reopening_win[win] = true
  local set_ok, set_err = pcall(vim.api.nvim_win_set_buf, win, buf)
  reopening_win[win] = nil
  if not set_ok then
    buffer_states[buf] = nil
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    restore_win_opts(win)
    error(set_err)
  end

  -- Set filetype after state is registered and buffer is attached so FileType autocmds can bind keys.
  vim.bo[buf].filetype = "startup"

  apply_dashboard_win_opts(win)

  -- Remove the initial unused empty unnamed buffer so :ls stays clean.
  if prev_was_empty and prev_buf ~= buf and vim.api.nvim_buf_is_valid(prev_buf) then
    if #vim.fn.win_findbuf(prev_buf) == 0 then
      pcall(vim.api.nvim_buf_delete, prev_buf, { force = true })
    end
  end

  vim.api.nvim_create_autocmd("BufWinLeave", {
    buffer = buf,
    once = true,
    callback = function()
      restore_win_opts(win)
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      buffer_states[buf] = nil
    end,
  })

  if #item_rows > 0 then
    local snapping = false
    vim.api.nvim_create_autocmd("CursorMoved", {
      buffer = buf,
      callback = function()
        if snapping then
          return
        end
        snapping = true
        snap_to_nearest_item(state, vim.api.nvim_get_current_win())
        snapping = false
      end,
    })
  end

  if first_item_line and first_item_line <= #lines then
    set_item_cursor(state, win, first_item_line)
  end

  return buf
end

return M
