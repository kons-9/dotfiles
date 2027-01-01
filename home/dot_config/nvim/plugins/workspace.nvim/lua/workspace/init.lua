---@class WorkspaceConfig
---@field recent_file string
---@field max_recent integer

local jsonc = require("workspace.core.jsonc")
local model = require("workspace.core.model")
local git = require("workspace.integrations.git")
local storage = require("workspace.storage")
local selector = require("workspace.selector")

local M = {}

---@param state WorkspaceState|nil
local function emit_changed(state)
  vim.api.nvim_exec_autocmds("User", {
    pattern = "WorkspaceChanged",
    modeline = false,
    data = state and vim.deepcopy(state) or nil,
  })
end

---@return WorkspaceConfig
local function default_config()
  return {
    recent_file = storage.default_recent_file(),
    max_recent = 20,
  }
end

---@type WorkspaceConfig
local config = default_config()

---@type WorkspaceState|nil
local current_state = nil

---@param opts? { recent_file?: string, max_recent?: integer }
function M.setup(opts)
  config = vim.tbl_deep_extend("force", default_config(), opts or {})
  if type(config.recent_file) == "string" and config.recent_file ~= "" then
    config.recent_file = model.normalize_path(config.recent_file)
  end
end

---@param file_path string
---@return WorkspaceState|nil, string|nil
function M.load(file_path)
  if type(file_path) ~= "string" or file_path == "" then
    return nil, "workspace file path is required"
  end

  local cwd = vim.fn.getcwd()
  local abs_file = model.resolve_path(file_path, nil, { cwd = cwd })
  if not storage.is_file(abs_file) then
    return nil, ("workspace file not found: %s"):format(abs_file)
  end

  local content, read_err = storage.read_file(abs_file)
  if not content then
    return nil, ("failed to read workspace file %s: %s"):format(abs_file, tostring(read_err))
  end

  local decoded, parse_err = jsonc.decode(content, vim.json.decode)
  if not decoded then
    return nil, ("failed to parse workspace file %s: %s"):format(abs_file, tostring(parse_err))
  end

  local state, build_err, warnings = model.build_state(abs_file, decoded, {
    cwd = cwd,
    is_dir = storage.is_dir,
    find_git_root = git.find_root,
  })
  if not state then
    return nil, build_err
  end

  for _, warning in ipairs(warnings) do
    vim.notify(warning.message, vim.log.levels.WARN)
  end

  current_state = state
  storage.record_recent(config.recent_file, abs_file, config.max_recent)
  emit_changed(state)

  return model.deepcopy(state), nil
end

function M.clear()
  current_state = nil
  emit_changed(nil)
end

---@return WorkspaceState|nil
function M.current()
  if not current_state then
    return nil
  end
  return model.deepcopy(current_state)
end

---@return WorkspaceFolder[]
function M.get_folders()
  return model.get_folders(current_state, vim.fn.getcwd(), {
    find_git_root = git.find_root,
  })
end

---@return WorkspaceFolder[]
function M.get_repos()
  return model.get_repos(M.get_folders())
end

---@return string[]
function M.get_paths()
  return model.get_paths(M.get_folders())
end

function M.select()
  local recent = storage.read_recent(config.recent_file)
  local cwd = model.normalize_path(vim.fn.getcwd())
  local cwd_files = storage.list_cwd_workspaces(cwd)
  local candidates = model.merge_candidates(recent, cwd_files, {
    is_file = storage.is_file,
  })
  selector.select(candidates, M.load)
end

---@return string
function M.info()
  local folders = M.get_folders()
  local repos = model.get_repos(folders)
  return selector.show_info(current_state, folders, repos)
end

return M
