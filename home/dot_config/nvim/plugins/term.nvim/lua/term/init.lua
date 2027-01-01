local State = require("term.core.state")
local window = require("term.window")

local M = {}

local DEFAULT_CONFIG = {
  height = 20,
  shell = nil,
  float_border = "rounded",
}

local config = vim.deepcopy(DEFAULT_CONFIG)
local registry = State.new()

---@param opts? { id?: integer|string, name?: string, layout?: "split"|"float", cmd?: string|string[] }
---@return integer|string id
---@return string|nil default_name
local function resolve_target(opts)
  if opts.id ~= nil then
    return opts.id, opts.name
  end
  if opts.layout == "float" then
    if opts.cmd ~= nil and opts.cmd ~= "" then
      local label = type(opts.cmd) == "table" and table.concat(opts.cmd, " ") or tostring(opts.cmd)
      local key = "float:" .. label
      return key, key
    end
    return "float", "float"
  end
  return 1, opts.name or "term-1"
end

---Configure term.nvim defaults.
---@param opts? { height?: integer, shell?: string, float_border?: string|table }
function M.setup(opts)
  config = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULT_CONFIG), opts or {})
end

---Toggle a managed terminal window.
---Reuses a living terminal buffer when reopened, or launches a new one if none/exited.
---@param opts? { id?: integer|string, name?: string, size?: integer, layout?: "split"|"float", cmd?: string|string[] }
---@return TermEntry|nil entry
---@return integer|nil winid
function M.toggle(opts)
  opts = opts or {}

  local req_layout = opts.layout ~= nil and State.normalize_layout(opts.layout) or nil
  local target_id, default_name = resolve_target(opts)
  local entry = registry:get(target_id)

  -- If this terminal is already visible in any window, close those windows.
  if entry then
    local open_wins = window.find_wins_for_buf(entry.bufnr)
    if #open_wins > 0 then
      registry:set_last_active(entry.id)
      for _, winid in ipairs(open_wins) do
        window.close_win(winid)
      end
      if not window.is_terminal_alive(entry.bufnr) then
        window.delete_buf(entry.bufnr)
        entry = registry:clear_bufnr(entry.id)
      end
      return entry, nil
    end
  end

  local layout = req_layout or (entry and entry.layout) or "split"
  local height
  if layout == "split" then
    height = opts.size or (entry and entry.height) or config.height
  else
    height = opts.size
  end

  -- Reuse living terminal buffer if available.
  if entry and window.is_terminal_alive(entry.bufnr) then
    local winid = window.open(entry.bufnr, {
      layout = layout,
      height = height,
      border = config.float_border,
    })
    pcall(vim.cmd, "startinsert")
    entry = registry:update(entry.id, {
      height = opts.size or entry.height,
      layout = layout,
    })
    registry:set_last_active(entry.id)
    return entry, winid
  end

  -- Clean up any dead/exited buffer before launching a fresh terminal.
  if entry and entry.bufnr then
    window.delete_buf(entry.bufnr)
  end

  local cmd = opts.cmd
  if cmd == nil and entry then
    cmd = entry.cmd
  end

  local bufnr, winid, _, err = window.create_terminal({
    layout = layout,
    height = height,
    border = config.float_border,
    cmd = cmd,
    shell = config.shell,
  })
  if not bufnr then
    vim.notify(("term: %s"):format(err or "failed to open terminal"), vim.log.levels.ERROR)
    return nil, nil
  end

  entry = registry:add({
    id = target_id,
    name = (entry and entry.name) or default_name,
    bufnr = bufnr,
    height = layout == "split" and height or opts.size,
    layout = layout,
    cmd = cmd,
  })
  registry:set_last_active(entry.id)
  return entry, winid
end

---Close all open windows belonging to managed terminals.
---@return integer closed_count
function M.close_all()
  local closed = 0
  for _, entry in ipairs(registry:list()) do
    local wins = window.find_wins_for_buf(entry.bufnr)
    for _, winid in ipairs(wins) do
      if window.close_win(winid) then
        closed = closed + 1
      end
    end
  end
  return closed
end

---If any managed terminal window is open, close all of them;
---otherwise reopen the last active terminal (or the default terminal).
---@return TermEntry|nil entry
---@return integer|nil winid
function M.toggle_all()
  local cur_entry = registry:get_by_bufnr(vim.api.nvim_get_current_buf())
  if cur_entry then
    registry:set_last_active(cur_entry.id)
  end

  local closed = M.close_all()
  if closed > 0 then
    return nil, nil
  end

  local last = registry:get_last_active()
  if last then
    return M.toggle({
      id = last.id,
      size = last.layout == "split" and last.height or nil,
      layout = last.layout,
      cmd = last.cmd,
    })
  end

  return M.toggle()
end

---Return a snapshot list of registered terminal entries.
---@return TermEntry[]
function M.list()
  return registry:list()
end

return M
