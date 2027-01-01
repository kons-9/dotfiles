local M = {}
local api, uv, fs = vim.api, vim.uv, vim.fs
local windows = vim.fn.has("win32") == 1
local max_comment_bytes = 16 * 1024
local git_root_cache = {}
local entries_by_root = {}
local rendered_bufs = {}

local function report(message)
  vim.notify(message, vim.log.levels.WARN, { title = "AgentChat Review" })
end

local function normalize(path)
  return fs.normalize(path, { expand_env = false })
end

local function path_key(path)
  return windows and path:lower() or path
end

local function real_dir(path)
  local real = uv.fs_realpath(path)
  if real and (uv.fs_stat(real) or {}).type == "directory" then return normalize(real) end
end

local function git_root(path)
  local key = path_key(path)
  local cached = git_root_cache[key]
  if cached ~= nil then return cached or nil end
  -- A .git file also marks a linked worktree, which has its own review comments.
  local root = fs.root(path, ".git")
  local resolved = root and real_dir(root) or nil
  git_root_cache[key] = resolved or false
  return resolved
end

local function stat_mtime_key(stat)
  if not stat or not stat.mtime then return nil end
  return tostring(stat.mtime.sec) .. ":" .. tostring(stat.mtime.nsec)
end

local function store_root()
  return fs.joinpath(vim.fn.stdpath("state"), "agent_chat_review")
end

local function invalidate_entries(root)
  if root then
    entries_by_root[path_key(root)] = nil
  else
    entries_by_root = {}
  end
end

local function workspace_root(cwd)
  cwd = cwd or vim.fn.getcwd()
  local dir = cwd ~= "" and real_dir(fs.abspath(cwd))
  if not dir then return nil, "Review working directory does not exist: " .. cwd end
  return git_root(dir) or dir
end

local function buffer_cwd(buf)
  if buf == api.nvim_get_current_buf() then return vim.fn.getcwd() end
  local win = vim.fn.win_findbuf(buf)[1]
  if not win then return vim.fn.getcwd() end
  local tab, winnr = unpack(vim.fn.win_id2tabwin(win))
  return vim.fn.getcwd(winnr, tab)
end

local function buffer_target(buf)
  local name, buftype = api.nvim_buf_get_name(buf), vim.bo[buf].buftype
  local change = vim.b[buf].ai_review_change
  local path, root, side, err
  if buftype == "nofile" and vim.bo[buf].readonly and type(change) == "table"
      and type(change.repo_root) == "string" and change.repo_root ~= ""
      and type(change.path) == "string" and change.path ~= "" then
    root, err = workspace_root(change.repo_root)
    path, side = change.path, "base"
  elseif buftype == "" and name ~= "" and not name:match("^%a[%w+.-]*://") then
    local parent = fs.dirname(name)
    local dir = real_dir(parent)
    root = git_root(dir or parent)
    if not root then root, err = workspace_root(buffer_cwd(buf)) end
    if root then
      path = normalize(dir and fs.joinpath(dir, fs.basename(name)) or name)
      local prefix = root:gsub("/+$", "") .. "/"
      if not vim.startswith(path_key(path), path_key(prefix)) then
        return nil, "The file is outside the current review workspace. Change to its working directory first."
      end
      path = path:sub(#prefix + 1)
    end
    side = "current"
  else
    return nil, "Open a file or an ai-review diff pane to add a review comment."
  end
  if not root then return nil, err end
  return { root = root, path = path, side = side }
end

local function capture()
  local target, err = buffer_target(api.nvim_get_current_buf())
  if not target then return nil, err end
  local mode = api.nvim_get_mode().mode
  local visual = mode == "v" or mode == "V" or mode == "\22"
  local last = api.nvim_win_get_cursor(0)[1]
  local first = last
  if visual then
    local anchor, cursor = vim.fn.getpos("v"), vim.fn.getpos(".")
    if anchor[2] > cursor[2] then anchor, cursor = cursor, anchor end
    first, last = anchor[2], cursor[2]
    if mode == "v" and vim.o.selection == "exclusive" and first < last and cursor[3] == 1 and cursor[4] == 0 then
      last = last - 1
    end
  end
  return { root = target.root, visual = visual, item = { path = target.path, first = first, last = last, side = target.side } }
end

local function store_path(root, create)
  local state = vim.fn.stdpath("state")
  local store = fs.joinpath(state, "agent_chat_review")
  local workspace = fs.joinpath(store, vim.fn.sha256(path_key(root)))
  if create then
    local ok, err = pcall(vim.fn.mkdir, state, "p", 448)
    if not ok then return nil, err end
  end
  local last_stat
  for _, dir in ipairs({ store, workspace }) do
    if create then
      local ok, err, code = uv.fs_mkdir(dir, 448) -- 0700
      if not ok and code ~= "EEXIST" then return nil, err end
    end
    local stat, err, code = uv.fs_lstat(dir)
    if not stat and code == "ENOENT" and not create then return nil end
    if not stat then return nil, err end
    if stat.type ~= "directory" then return nil, "Not a review state directory: " .. dir end
    last_stat = stat
  end
  return workspace, nil, last_stat
end

local function atomic_write(dir, path, item)
  local ok, encoded = pcall(vim.json.encode, item)
  if not ok then return nil, encoded end
  local fd, temp, err = uv.fs_mkstemp(fs.joinpath(dir, ".comment-XXXXXX")) -- 0600
  if not fd then return nil, temp or err end
  local written, write_err = uv.fs_write(fd, encoded, 0)
  local synced, sync_err
  if written == #encoded then synced, sync_err = uv.fs_fsync(fd) end
  local closed, close_err = uv.fs_close(fd)
  if synced and closed then
    local renamed, rename_err = uv.fs_rename(temp, path)
    if renamed then return true end
    err = rename_err
  else
    err = write_err or sync_err or close_err or "Incomplete review comment write."
  end
  uv.fs_unlink(temp)
  return nil, err
end

local function nonblank(value)
  return type(value) == "string" and vim.trim(value) ~= ""
end

local function read_item(path)
  local stat, err, code = uv.fs_lstat(path)
  if not stat then return nil, err, code end
  if stat.type ~= "file" then return nil, "Not a review comment file: " .. path end
  local fd, open_err, open_code = uv.fs_open(path, "r", 0)
  if not fd then return nil, open_err, open_code end
  local info, info_err = uv.fs_fstat(fd)
  local raw, read_err
  if info and info.type == "file" and info.size <= max_comment_bytes * 8 then
    raw, read_err = uv.fs_read(fd, info.size, 0)
  else
    read_err = "Invalid or oversized saved review comment: " .. path
  end
  uv.fs_close(fd)
  if not raw then return nil, info_err or read_err end
  local ok, item = pcall(vim.json.decode, raw)
  if not ok or type(item) ~= "table" or not nonblank(item.path) or not nonblank(item.text)
      or (item.side ~= "base" and item.side ~= "current")
      or type(item.first) ~= "number" or item.first < 1 or item.first % 1 ~= 0
      or type(item.last) ~= "number" or item.last < item.first or item.last % 1 ~= 0 then
    return nil, "Invalid saved review comment: " .. path
  end
  return item
end

local function load_entries(root)
  local dir, dir_err, stat = store_path(root)
  if dir_err then return nil, dir_err end
  local root_id = path_key(root)
  if not dir then
    entries_by_root[root_id] = nil
    return {}
  end
  local mtime = stat_mtime_key(stat)
  local cached = entries_by_root[root_id]
  if cached and cached.dir == dir and cached.mtime == mtime then
    return cached.entries
  end
  local entries = {}
  local scan, err = uv.fs_scandir(dir)
  if not scan then return nil, err end
  while true do
    local name = uv.fs_scandir_next(scan)
    if not name then break end
    if name:match("^%x+%.json$") then
      local path = fs.joinpath(dir, name)
      local item, read_err, code = read_item(path)
      if item then
        entries[#entries + 1] = { name = name, item = item }
      elseif code ~= "ENOENT" then
        return nil, read_err
      end
    end
  end
  table.sort(entries, function(a, b) return a.name < b.name end)
  entries_by_root[root_id] = { dir = dir, mtime = mtime, entries = entries }
  return entries
end

local function load(cwd)
  local root, root_err = workspace_root(cwd)
  if not root then return nil, root_err end
  local entries, err = load_entries(root)
  if not entries then return nil, err end
  if #entries == 0 then return nil, "No saved review comments for " .. root end
  return entries, nil, root
end

local function has_rendered_marks(buf)
  if rendered_bufs[buf] then return true end
  local ns = api.nvim_get_namespaces()["agent_chat.review_comments"]
  if ns and #api.nvim_buf_get_extmarks(buf, ns, 0, -1, { limit = 1 }) > 0 then
    rendered_bufs[buf] = true
    return true
  end
  return false
end

local function render(buf, target, entries)
  local items = {}
  if target and entries then
    for _, entry in ipairs(entries) do
      local item = entry.item
      if item.side == target.side and path_key(item.path) == path_key(target.path) then
        items[#items + 1] = item
      end
    end
  end
  if #items == 0 and not has_rendered_marks(buf) then return end
  rendered_bufs[buf] = #items > 0 or nil
  require("agent_chat.ui.review_comment").render(buf, items)
end

local function redraw(buf)
  if not api.nvim_buf_is_loaded(buf) then return end
  if not has_rendered_marks(buf) and not uv.fs_stat(store_root()) then return end
  local target = buffer_target(buf)
  render(buf, target, target and load_entries(target.root))
end

local function refresh_workspace(root)
  invalidate_entries(root)
  local entries = load_entries(root)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      local target = buffer_target(buf)
      if target and path_key(target.root) == path_key(root) then
        render(buf, target, entries)
      end
    end
  end
end

function M.setup()
  local group = api.nvim_create_augroup("AgentChatReviewComments", { clear = true })
  api.nvim_create_autocmd({ "BufWinEnter", "BufFilePost" }, {
    group = group,
    desc = "Show saved AgentChat review comments in the displayed file",
    callback = function(ev) redraw(ev.buf) end,
  })
  api.nvim_create_autocmd("DirChanged", {
    group = group,
    desc = "Refresh AgentChat review comments after changing directory",
    callback = function(ev)
      git_root_cache = {}
      redraw(ev.buf)
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev) rendered_bufs[ev.buf] = nil end,
  })
  redraw(api.nvim_get_current_buf())
end

local function location(item)
  local range = item.first == item.last and tostring(item.first) or ("%d-%d"):format(item.first, item.last)
  return ("%s:%s (%s)"):format(vim.fn.strtrans(item.path), range, item.side)
end

--- Capture the current line or live Visual line range before opening the input UI.
function M.comment()
  local target, err = capture()
  if not target then return report(err) end
  if target.visual then vim.cmd.normal({ args = { "\27" }, bang = true }) end
  require("agent_chat.ui.review_comment").open(location(target.item), function(text)
    if not nonblank(text) then return end
    if #text > max_comment_bytes then return report("Review comments must be at most 16 KiB.") end
    local dir, dir_err = store_path(target.root, true)
    if not dir then return report(dir_err) end
    local random, random_err = uv.random(16)
    if not random then return report(random_err) end
    local id = tostring(os.time()) .. (random:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
    target.item.text = text
    local ok, write_err = atomic_write(dir, fs.joinpath(dir, id .. ".json"), target.item)
    if not ok then return report(write_err) end
    refresh_workspace(target.root)
    vim.notify("Review comment saved", vim.log.levels.INFO, { title = "AgentChat Review" })
  end)
end

--- Format saved workspace comments without writing, consuming, or submitting them.
---@param cwd? string
---@return { label: string, text: string }?, string?
function M.attachment(cwd)
  local entries, err = load(cwd)
  if not entries then return nil, err end
  local lines = {}
  for _, entry in ipairs(entries) do
    lines[#lines + 1] = location(entry.item) .. "\n" .. entry.item.text
  end
  return { label = "Code review", text = table.concat(lines, "\n\n") }
end

local function update(root, entry, text)
  local dir, dir_err = store_path(root)
  if not dir then return report(dir_err or "The review workspace no longer has saved comments.") end
  local path = fs.joinpath(dir, entry.name)
  local current, err, code = read_item(path)
  if code == "ENOENT" or (current and not vim.deep_equal(current, entry.item)) then
    return report("Review comment changed; reopen the list to edit or delete it.")
  end
  if not current then return report(err) end
  local ok, update_err
  if text then
    current.text = text
    ok, update_err = atomic_write(dir, path, current)
  else
    ok, update_err = uv.fs_unlink(path)
  end
  if not ok then return report(update_err) end
  refresh_workspace(root)
end

--- Select a saved review comment to edit or delete.
---@param cwd? string
function M.list(cwd)
  local entries, err, root = load(cwd)
  if not entries then return report(err) end
  vim.ui.select(entries, {
    prompt = "Review comments",
    format_item = function(entry)
      return location(entry.item) .. " — " .. entry.item.text:gsub("%c", " ")
    end,
  }, function(entry)
    if not entry then return end
    vim.ui.select({ "Edit", "Delete" }, { prompt = location(entry.item) }, function(action)
      if action == "Edit" then
        vim.ui.input({ prompt = "Edit review comment: ", default = entry.item.text }, function(text)
          if not nonblank(text) then return end
          if #text > max_comment_bytes then return report("Review comments must be at most 16 KiB.") end
          update(root, entry, text)
        end)
      elseif action == "Delete" then
        update(root, entry)
      end
    end)
  end)
end

return M
