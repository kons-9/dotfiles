local M = {}
local uv = vim.uv
local cache = {}

local function mtime_key(stat)
  if not stat or not stat.mtime then return nil end
  return tostring(stat.mtime.sec) .. ":" .. tostring(stat.mtime.nsec) .. ":" .. tostring(stat.size or 0)
end

local function path(snapshot)
  local identity = snapshot.piSessionId and ("pi:" .. snapshot.piSessionId) or ("live:" .. snapshot.id)
  return vim.fs.joinpath(vim.fn.stdpath("state"), "agent_chat", "session_titles", vim.fn.sha256(identity))
end

function M.get(snapshot)
  if not snapshot.id then return end -- Saved history rows aren't live sessions.
  local file = path(snapshot)
  local stat = uv.fs_stat(file)
  if not stat or stat.type ~= "file" then
    cache[file] = nil
    return
  end
  local key = mtime_key(stat)
  local entry = cache[file]
  if entry and entry.key == key then return entry.value end
  if vim.fn.filereadable(file) ~= 1 then return end
  local ok, lines = pcall(vim.fn.readfile, file, "", 1)
  if ok then
    cache[file] = { key = key, value = lines[1] }
    return lines[1]
  end
end

function M.set(snapshot, value)
  local file = path(snapshot)
  if value == "" then
    if vim.fn.delete(file) == 0 or vim.fn.filereadable(file) == 0 then
      cache[file] = nil
      return true
    end
    return nil, "表示名を削除できませんでした"
  end
  local ok, err = pcall(function()
    vim.fn.mkdir(vim.fs.dirname(file), "p", 448)
    if vim.fn.writefile({ value }, file) ~= 0 then error("表示名を書き込めませんでした", 0) end
  end)
  if ok then
    local stat = uv.fs_stat(file)
    cache[file] = stat and { key = mtime_key(stat), value = value } or nil
  end
  return ok, err
end

return M
