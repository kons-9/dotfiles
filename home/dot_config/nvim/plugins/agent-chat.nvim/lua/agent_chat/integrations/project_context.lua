local M = {}
local uv, fs = vim.uv, vim.fs
local windows = vim.fn.has("win32") == 1
local filenames = windows
  and { "AGENTS.override.md", "AGENTS.md", "CLAUDE.md" }
  or { "AGENTS.override.md", "AGENTS.md", "AGENTS.MD", "CLAUDE.md", "CLAUDE.MD" }

local function normalize(path)
  return fs.normalize(path, { expand_env = false })
end

local function absolute(path)
  if windows then return path:match("^[a-zA-Z]:/") or path:match("^//[^/]+/[^/]+") end
  return path:sub(1, 1) == "/"
end

local function key(path)
  path = normalize(path)
  return windows and vim.fn.tolower(path) or path
end

local function file_in(dir)
  for _, name in ipairs(filenames) do
    local path = fs.joinpath(dir, name)
    local stat = uv.fs_stat(path)
    if stat and stat.type == "file" and uv.fs_access(path, "R") then return path end
  end
end

-- Independent prediction of Pi's regular discovery rules. Never read or send
-- instruction contents. Backend-specific overrides are visible in the diff.
function M.discover(cwd)
  if type(cwd) ~= "string" then return end
  cwd = normalize(cwd)
  local stat = absolute(cwd) and uv.fs_stat(cwd)
  if not stat or stat.type ~= "directory" then return end

  local agent = vim.env.PI_CODING_AGENT_DIR
  if not agent or agent == "" then
    local home = uv.os_homedir()
    if home then agent = fs.joinpath(home, ".pi", "agent") end
  end
  local paths, ancestors, seen = {}, {}, {}
  local function add(list, dir)
    local path = file_in(dir)
    if not path then return end
    local id = key(path)
    if seen[id] then return end
    seen[id] = true
    list[#list + 1] = path
  end
  if agent then
    agent = normalize(agent)
    add(paths, absolute(agent) and agent or normalize(fs.joinpath(cwd, agent)))
  end
  local dir = cwd
  while dir do
    add(ancestors, dir)
    if windows and dir:match("^//[^/]+/[^/]+/?$") then break end -- the UNC share is the root
    local parent = fs.dirname(dir)
    if parent == dir then break end
    dir = parent
  end
  for index = #ancestors, 1, -1 do paths[#paths + 1] = ancestors[index] end
  return paths
end

function M.diff(detected, reported)
  local function only(paths, others)
    local keys, missing = {}, {}
    for _, path in ipairs(others) do keys[key(path)] = true end
    for _, path in ipairs(paths) do
      if not keys[key(path)] then missing[#missing + 1] = path end
    end
    return missing
  end
  return only(detected, reported), only(reported, detected)
end

return M
