---@class SessionConfig
---@field root_dir string
---@field suppressed_dirs string[]
---@field sessionoptions? string|nil
---@field transient_filetypes? string[]|table<string, boolean>
---@field transient_buftypes? string[]|table<string, boolean>
---@field is_transient_buf? fun(bufnr: integer): boolean
---@field before_restore? fun(session_name: string)
---@field after_restore? fun(session_name: string)
---@field save_extra_data? fun(session_name: string): any
---@field restore_extra_data? fun(session_name: string, data: any)

local model = require("session.core.model")
local workspace = require("session.integrations.workspace")
local store = require("session.store")

local M = {}

local NOTIFY_PREFIX = "session.nvim: "

---@param msg string
local function notify_info(msg)
  vim.notify(NOTIFY_PREFIX .. msg, vim.log.levels.INFO)
end

---@param msg string
local function notify_warn(msg)
  vim.notify(NOTIFY_PREFIX .. msg, vim.log.levels.WARN)
end

---@param msg string
local function notify_error(msg)
  vim.notify(NOTIFY_PREFIX .. msg, vim.log.levels.ERROR)
end

---@return SessionConfig
local function default_config()
  return {
    root_dir = store.default_root_dir(),
    suppressed_dirs = {},
    sessionoptions = nil,
    transient_filetypes = nil,
    transient_buftypes = nil,
    is_transient_buf = nil,
    before_restore = nil,
    after_restore = nil,
    save_extra_data = nil,
    restore_extra_data = nil,
  }
end

---@type SessionConfig
local config = default_config()

---@param opts? SessionConfig
function M.setup(opts)
  config = vim.tbl_deep_extend("force", default_config(), opts or {})
  if type(config.root_dir) == "string" and config.root_dir ~= "" then
    config.root_dir = model.normalize_path(config.root_dir)
  end
end

---@param name? string
---@return boolean
function M.save(name)
  local cwd = vim.fn.getcwd()
  local explicit = type(name) == "string" and model.trim(name) ~= ""

  if not explicit and model.is_suppressed_dir(cwd, config.suppressed_dirs) then
    notify_warn(("suppressed directory, skipping save: %s"):format(model.normalize_path(cwd)))
    return false
  end

  local session_name, name_err = model.resolve_session_name(explicit and name or nil, cwd)
  if not session_name then
    notify_error(name_err or "unable to resolve session name")
    return false
  end

  local paths, path_err = model.session_paths(config.root_dir, session_name)
  if not paths then
    notify_error(path_err or "unable to compute session paths")
    return false
  end

  local extra = nil
  if type(config.save_extra_data) == "function" then
    local ok_extra, extra_or_err = pcall(config.save_extra_data, session_name)
    if ok_extra then
      extra = extra_or_err
    else
      notify_warn("save_extra_data failed: " .. tostring(extra_or_err))
    end
  end

  local workspace_file = workspace.get_current_file()

  local ok_sess, sess_err = store.write_session(paths.session_file, config.sessionoptions)
  if not ok_sess then
    notify_error("failed to save session: " .. tostring(sess_err))
    return false
  end

  local meta = model.build_metadata({
    workspace_file = workspace_file,
    extra = extra,
  })
  local ok_meta, meta_err = store.write_metadata(paths.meta_file, meta)
  if not ok_meta then
    notify_warn("session saved, but failed to write metadata: " .. tostring(meta_err))
  end

  notify_info(("saved session: %s"):format(session_name))
  return true
end

---@param name? string
---@return boolean
function M.restore(name)
  local cwd = vim.fn.getcwd()
  local explicit = type(name) == "string" and model.trim(name) ~= ""

  if not explicit and model.is_suppressed_dir(cwd, config.suppressed_dirs) then
    notify_warn(("suppressed directory, skipping restore: %s"):format(model.normalize_path(cwd)))
    return false
  end

  local session_name, name_err = model.resolve_session_name(explicit and name or nil, cwd)
  if not session_name then
    notify_error(name_err or "unable to resolve session name")
    return false
  end

  local paths, path_err = model.session_paths(config.root_dir, session_name)
  if not paths then
    notify_error(path_err or "unable to compute session paths")
    return false
  end

  if not store.is_file(paths.session_file) then
    notify_warn(("session not found: %s"):format(session_name))
    return false
  end

  local meta, meta_err = store.read_metadata(paths.meta_file)
  if meta_err then
    notify_warn("failed to read metadata: " .. tostring(meta_err))
  end

  local ok_src, src_err = store.source_session(paths.session_file, session_name, {
    transient_filetypes = config.transient_filetypes,
    transient_buftypes = config.transient_buftypes,
    is_transient_buf = config.is_transient_buf,
    before_restore = config.before_restore,
    after_restore = config.after_restore,
  })
  if not ok_src then
    notify_error("failed to restore session: " .. tostring(src_err))
    return false
  end

  if meta and meta.workspace_file then
    local ok_ws, ws_err = workspace.restore_file(meta.workspace_file)
    if not ok_ws then
      notify_warn("failed to restore workspace: " .. tostring(ws_err))
    end
  end

  if meta and meta.extra ~= nil and type(config.restore_extra_data) == "function" then
    local ok_extra, extra_err = pcall(config.restore_extra_data, session_name, meta.extra)
    if not ok_extra then
      notify_warn("restore_extra_data failed: " .. tostring(extra_err))
    end
  end

  notify_info(("restored session: %s"):format(session_name))
  return true
end

---@return string[]
function M.list()
  return store.list_sessions(config.root_dir)
end

return M
