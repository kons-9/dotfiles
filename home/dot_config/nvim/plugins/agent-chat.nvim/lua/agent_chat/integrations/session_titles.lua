local M = {}

local function path(snapshot)
  local identity = snapshot.piSessionId and ("pi:" .. snapshot.piSessionId) or ("live:" .. snapshot.id)
  return vim.fs.joinpath(vim.fn.stdpath("state"), "agent_chat", "session_titles", vim.fn.sha256(identity))
end

function M.get(snapshot)
  if not snapshot.id then return end -- Saved history rows aren't live sessions.
  local file = path(snapshot)
  if vim.fn.filereadable(file) ~= 1 then return end
  local ok, lines = pcall(vim.fn.readfile, file, "", 1)
  if ok then return lines[1] end
end

function M.set(snapshot, value)
  local file = path(snapshot)
  if value == "" then
    if vim.fn.delete(file) == 0 or vim.fn.filereadable(file) == 0 then return true end
    return nil, "表示名を削除できませんでした"
  end
  local ok, err = pcall(function()
    vim.fn.mkdir(vim.fs.dirname(file), "p", 448)
    if vim.fn.writefile({ value }, file) ~= 0 then error("表示名を書き込めませんでした", 0) end
  end)
  return ok, err
end

return M
