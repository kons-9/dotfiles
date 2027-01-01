local model = require("session.core.model")

local M = {}

local uv = vim.uv or vim.loop

M.DEFAULT_TRANSIENT_FILETYPES = {
  checkhealth = true,
  qf = true,
  help = true,
}

M.DEFAULT_TRANSIENT_BUFTYPES = {
  terminal = true,
  prompt = true,
  quickfix = true,
  help = true,
}

---@param list_or_map? string[]|table<string, boolean>
---@param defaults table<string, boolean>
---@return table<string, boolean>
local function normalize_set(list_or_map, defaults)
  local set = {}
  for k, v in pairs(defaults) do
    if v then
      set[k] = true
    end
  end
  if type(list_or_map) ~= "table" then
    return set
  end
  for k, v in pairs(list_or_map) do
    if type(k) == "number" and type(v) == "string" and v ~= "" then
      set[v] = true
    elseif type(k) == "string" and k ~= "" then
      set[k] = v and true or nil
    end
  end
  return set
end

---@return string
function M.default_root_dir()
  local base = os.getenv("XDG_CACHE_HOME") or vim.fn.stdpath("cache")
  return model.normalize_path(vim.fs.joinpath(base, "nvim_sessions"))
end

---@param path string
---@return string|nil
function M.stat_type(path)
  local st = uv.fs_stat(path)
  return st and st.type or nil
end

---@param path string
---@return boolean
function M.is_file(path)
  return M.stat_type(path) == "file"
end

---@param path string
---@return boolean
function M.is_dir(path)
  return M.stat_type(path) == "directory"
end

---@param win integer
---@return boolean
local function is_floating_win(win)
  local ok, cfg = pcall(vim.api.nvim_win_get_config, win)
  return ok and type(cfg) == "table" and cfg.relative ~= nil and cfg.relative ~= ""
end

---@param tab integer
---@return integer
local function count_non_floating_wins(tab)
  local count = 0
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    if vim.api.nvim_win_is_valid(w) and not is_floating_win(w) then
      count = count + 1
    end
  end
  return count
end

---@param bufnr integer
---@param ft_set table<string, boolean>
---@param bt_set table<string, boolean>
---@param predicate? fun(bufnr: integer): boolean
---@return boolean
local function is_transient_buffer(bufnr, ft_set, bt_set, predicate)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end

  local bt = vim.bo[bufnr].buftype
  local ft = vim.bo[bufnr].filetype

  if bt_set[bt] or ft_set[ft] then
    return true
  end

  -- Never discard a modified normal file buffer.
  if bt == "" and vim.bo[bufnr].modified then
    return false
  end

  if type(predicate) == "function" then
    local ok, res = pcall(predicate, bufnr)
    if ok and res then
      return true
    end
  end

  return false
end

---@class SessionCleanupOpts
---@field transient_filetypes? string[]|table<string, boolean>
---@field transient_buftypes? string[]|table<string, boolean>
---@field is_transient_buf? fun(bufnr: integer): boolean

---@param opts? SessionCleanupOpts
function M.cleanup_transient_buffers(opts)
  opts = opts or {}
  local ft_set = normalize_set(opts.transient_filetypes, M.DEFAULT_TRANSIENT_FILETYPES)
  local bt_set = normalize_set(opts.transient_buftypes, M.DEFAULT_TRANSIENT_BUFTYPES)
  local predicate = opts.is_transient_buf

  local targets = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if is_transient_buffer(bufnr, ft_set, bt_set, predicate) then
      targets[#targets + 1] = bufnr
    end
  end

  for _, bufnr in ipairs(targets) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      local wins = vim.fn.win_findbuf(bufnr)
      for _, win in ipairs(wins) do
        if vim.api.nvim_win_is_valid(win) then
          local tab = vim.api.nvim_win_get_tabpage(win)
          if is_floating_win(win) or count_non_floating_wins(tab) > 1 then
            pcall(vim.api.nvim_win_close, win, true)
          else
            local fresh = vim.api.nvim_create_buf(true, false)
            pcall(vim.api.nvim_win_set_buf, win, fresh)
          end
        end
      end
      if vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
      end
    end
  end
end

---@param session_file string
---@param sessionoptions? string|nil
---@return boolean, string|nil
function M.write_session(session_file, sessionoptions)
  local parent = vim.fs.dirname(session_file)
  if parent and parent ~= "" then
    pcall(vim.fn.mkdir, parent, "p")
  end

  local prev_sessionoptions = nil
  if type(sessionoptions) == "string" and sessionoptions ~= "" then
    prev_sessionoptions = vim.o.sessionoptions
    vim.o.sessionoptions = sessionoptions
  end

  local ok, err = pcall(vim.cmd, "mksession! " .. vim.fn.fnameescape(session_file))

  if prev_sessionoptions ~= nil then
    vim.o.sessionoptions = prev_sessionoptions
  end

  if not ok then
    return false, tostring(err)
  end
  return true, nil
end

---@class SessionRestoreOpts : SessionCleanupOpts
---@field before_restore? fun(session_name: string)
---@field after_restore? fun(session_name: string)

---@param session_file string
---@param session_name? string
---@param opts? SessionRestoreOpts
---@return boolean, string|nil
function M.source_session(session_file, session_name, opts)
  opts = opts or {}
  if not M.is_file(session_file) then
    return false, ("session file not found: %s"):format(session_file)
  end

  if type(opts.before_restore) == "function" then
    pcall(opts.before_restore, session_name)
  end
  M.cleanup_transient_buffers(opts)

  local ok, err = pcall(vim.cmd, "silent source " .. vim.fn.fnameescape(session_file))

  if ok and type(opts.after_restore) == "function" then
    pcall(opts.after_restore, session_name)
  end
  M.cleanup_transient_buffers(opts)

  if not ok then
    return false, tostring(err)
  end
  return true, nil
end

---@param meta_file string
---@param meta SessionMetadata
---@return boolean, string|nil
function M.write_metadata(meta_file, meta)
  if not model.has_metadata(meta) then
    if M.is_file(meta_file) then
      pcall(os.remove, meta_file)
    end
    return true, nil
  end

  local parent = vim.fs.dirname(meta_file)
  if parent and parent ~= "" then
    pcall(vim.fn.mkdir, parent, "p")
  end

  local ok_encode, encoded = pcall(vim.json.encode, meta)
  if not ok_encode then
    return false, tostring(encoded)
  end

  local f, open_err = io.open(meta_file, "wb")
  if not f then
    return false, open_err or "unable to open metadata file"
  end
  local ok_write, write_err = f:write(encoded)
  local ok_close, close_err = f:close()
  if not ok_write then
    return false, write_err or "unable to write metadata file"
  end
  if not ok_close then
    return false, close_err or "unable to close metadata file"
  end
  return true, nil
end

---@param meta_file string
---@return SessionMetadata|nil, string|nil
function M.read_metadata(meta_file)
  if not M.is_file(meta_file) then
    return nil, nil
  end

  local f, open_err = io.open(meta_file, "rb")
  if not f then
    return nil, open_err or "unable to open metadata file"
  end
  local content = f:read("*a")
  f:close()

  if not content or content == "" then
    return nil, nil
  end

  local ok_decode, decoded = pcall(vim.json.decode, content)
  if not ok_decode then
    return nil, tostring(decoded)
  end

  return model.validate_metadata(decoded)
end

---@param root_dir string
---@return string[]
function M.list_sessions(root_dir)
  if type(root_dir) ~= "string" or root_dir == "" or not M.is_dir(root_dir) then
    return {}
  end

  local handle = uv.fs_scandir(root_dir)
  if not handle then
    return {}
  end

  local names = {}
  while true do
    local entry, entry_type = uv.fs_scandir_next(handle)
    if not entry then
      break
    end
    local is_regular = entry_type == "file"
      or (entry_type == nil and M.is_file(vim.fs.joinpath(root_dir, entry)))
    if is_regular then
      local decoded = model.parse_session_filename(entry)
      if decoded then
        names[#names + 1] = decoded
      end
    end
  end

  table.sort(names)
  return names
end

return M
