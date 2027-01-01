-- Resolve the broker runtime from Neovim's environment, not an interactive shell.
local M = {}
local uv, fs = vim.uv, vim.fs
local windows = vim.fn.has("win32") == 1

local function absolute(path)
  if type(path) ~= "string" or path == "" then return end
  local unquoted = path:match('^"(.*)"$') or path
  local is_absolute = windows and (unquoted:match("^%a:[/\\]") or unquoted:match("^[/\\][/\\][^/\\]"))
    or (not windows and unquoted:sub(1, 1) == "/")
  if is_absolute then return fs.normalize(unquoted, { expand_env = false }) end
end

local function executable(path, only_exe)
  if not path or (windows and only_exe and not path:lower():match("%.exe$")) then return end
  local stat = uv.fs_stat(path)
  if stat and stat.type == "file" and (windows or vim.fn.executable(path) == 1) then return path end
end

local function lookup(name, dirs)
  local basename = windows and (name .. ".exe") or name
  for _, dir in ipairs(dirs) do
    local path = executable(fs.joinpath(dir, basename), true)
    if path then return path end
  end
end

local function path_dirs()
  local dirs = {}
  for _, entry in ipairs(vim.split(vim.env.PATH or "", windows and ";" or ":", { plain = true })) do
    local dir = absolute(entry)
    if dir then dirs[#dirs + 1] = dir end
  end
  return dirs
end

local function local_appdata()
  return absolute(vim.env.LOCALAPPDATA) or fs.joinpath(uv.os_homedir(), "AppData", "Local")
end

local function mise_shims()
  local configured = absolute(vim.env.MISE_SHIMS_DIR)
  if configured then return configured end
  local data = absolute(vim.env.MISE_DATA_DIR)
    or (windows and fs.joinpath(local_appdata(), "mise"))
    or fs.joinpath(absolute(vim.env.XDG_DATA_HOME) or fs.joinpath(uv.os_homedir(), ".local", "share"), "mise")
  return fs.joinpath(data, "shims")
end

local function path_key(path)
  local norm = fs.normalize(path, { expand_env = false })
  return windows and norm:lower() or norm
end

local function find_mise(dirs)
  local configured = vim.env.CHAT_BRIDGE_MISE_PATH
  if configured and configured ~= "" then
    local path = executable(absolute(configured), true)
    if not path then return nil, "CHAT_BRIDGE_MISE_PATH must point to an absolute executable path" end
    return path
  end

  local mise = lookup("mise", dirs)
  if mise then return mise end
  local home = uv.os_homedir()
  if not windows then
    return lookup("mise", { fs.joinpath(home, ".local", "bin"), "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin" })
  end

  local appdata = local_appdata()
  local winget = fs.joinpath(appdata, "Microsoft", "WinGet")
  mise = lookup("mise", {
    fs.joinpath(winget, "Links"), fs.joinpath(appdata, "mise", "bin"),
    fs.joinpath(home, ".local", "bin"), fs.joinpath(home, "scoop", "shims"),
  })
  if mise then return mise end
  local packages = fs.joinpath(winget, "Packages")
  local scan = uv.fs_scandir(packages)
  if scan then
    while true do
      local entry = uv.fs_scandir_next(scan)
      if not entry then break end
      if entry:lower():match("^jdx%.mise_microsoft%.winget%.source_") then
        mise = lookup("mise", { fs.joinpath(packages, entry, "mise", "bin") })
        if mise then return mise end
      end
    end
  end
end

-- vim.system implements argv quoting; do not route a user path through a shell.
local function run(argv, opts, done)
  local ok, failure = pcall(vim.system, argv, opts, vim.schedule_wrap(done))
  if not ok then done({ code = -1, stderr = tostring(failure) }) end
end

function M.resolve_node(done)
  local dirs = path_dirs()
  local mise, mise_err = find_mise(dirs)
  if mise_err then return done(mise_err) end

  local function probe(node, callback)
    run({ node, "--version" }, { text = true, timeout = 2500 }, function(result)
      local major = tonumber((result.stdout or ""):match("^v(%d+)%."))
      if result.code == 0 and major and major >= 22 then
        return done(nil, { node = node, mise = mise, version = vim.trim(result.stdout) })
      end
      local detail = major and ("Node.js " .. vim.trim(result.stdout) .. " is too old (22+ required)")
        or ("Could not run Node.js at " .. node)
      callback(detail)
    end)
  end

  local explicit = vim.env.CHAT_BRIDGE_NODE_PATH
  if explicit and explicit ~= "" then
    local node = executable(absolute(explicit), true)
    if not node then return done("CHAT_BRIDGE_NODE_PATH must point to an absolute Node.js executable") end
    return probe(node, done)
  end

  local direct, shims = nil, path_key(mise_shims())
  for _, dir in ipairs(dirs) do
    if path_key(dir) ~= shims then
      direct = lookup("node", { dir })
      if direct then break end
    end
  end

  local function via_mise(previous)
    if not mise then
      return done(previous or "Node.js 22+ was not found. Add Node or mise to PATH, or set CHAT_BRIDGE_NODE_PATH.")
    end
    run({ mise, "which", "node" }, {
      cwd = uv.os_homedir(), text = true, timeout = 3000,
      env = { MISE_AUTO_INSTALL = "false", MISE_EXEC_AUTO_INSTALL = "false", MISE_NOT_FOUND_AUTO_INSTALL = "false", MISE_NO_HOOKS = "true" },
    }, function(result)
      local resolved = result.code == 0 and vim.trim(result.stdout or "") or ""
      local node = executable(absolute(resolved), true)
      if not node then
        return done((previous and (previous .. "; ") or "")
          .. "mise could not resolve an installed Node.js. Check `mise which node` or set CHAT_BRIDGE_NODE_PATH.")
      end
      probe(node, done)
    end)
  end

  if direct then return probe(direct, via_mise) end
  via_mise()
end

function M.broker_env(resolved)
  return resolved.mise and { CHAT_BRIDGE_MISE_PATH = resolved.mise } or {}
end

return M
