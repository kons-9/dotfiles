local M = {}
local api = vim.api
local window_options = {}
local watching, check_pending

local function restore_options(win)
  local saved = window_options[win]
  window_options[win] = nil
  if not saved or not api.nvim_win_is_valid(win) then return false end
  local scope = { win = win, scope = "local" }
  for key, value in pairs(saved.applied) do
    -- A new buffer's ftplugin may already have set its own window options.
    if api.nvim_get_option_value(key, scope) == value then
      api.nvim_set_option_value(key, saved.original[key], scope)
    end
  end
  return true
end

local function watch_options()
  if watching then return end
  watching = true
  local group = api.nvim_create_augroup("AgentChatWindowOptions", { clear = true })
  api.nvim_create_autocmd({ "BufLeave", "BufWinEnter" }, {
    group = group,
    callback = function()
      if check_pending or next(window_options) == nil then return end
      check_pending = true
      vim.schedule(function()
        check_pending = false
        for win, saved in pairs(window_options) do
          if not M.owns(win, saved.buf) then restore_options(win) end
        end
      end)
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local win = tonumber(ev.match)
      if win then window_options[win] = nil end
    end,
  })
end

function M.set_options(win, options)
  watch_options()
  local saved = window_options[win]
  if not saved then
    saved = { buf = api.nvim_win_get_buf(win), original = {}, applied = {} }
    window_options[win] = saved
  end
  local scope = { win = win, scope = "local" }
  for key, value in pairs(options) do
    if saved.applied[key] == nil then saved.original[key] = api.nvim_get_option_value(key, scope) end
    api.nvim_set_option_value(key, value, scope)
    saved.applied[key] = api.nvim_get_option_value(key, scope)
  end
end

function M.bar(text, group)
  return "%#" .. group .. "#" .. text:gsub("%c", " "):gsub("%%", "%%%%")
end

function M.configure(win, surface, wrap)
  local options = {
    number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0",
    statuscolumn = "", colorcolumn = "", list = false, spell = false,
    wrap = wrap, linebreak = wrap, breakindent = false, scrolloff = 0, sidescrolloff = 0,
    winhighlight = "Normal:" .. surface .. ",NormalNC:" .. surface,
  }
  M.set_options(win, options)
end

function M.is_scratch(buf)
  return buf ~= nil and api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "nofile"
end

function M.owns(win, buf)
  -- :enew can repurpose an empty unnamed scratch buffer without changing its number.
  return win ~= nil and api.nvim_win_is_valid(win) and M.is_scratch(buf) and api.nvim_win_get_buf(win) == buf
end

function M.dismiss(win, buf, fallback)
  if win == nil then return end
  if not M.owns(win, buf) then return restore_options(win) end
  local tab = api.nvim_win_get_tabpage(win)
  local windows = api.nvim_tabpage_list_wins(tab)
  for _, other in ipairs(windows) do
    local config = api.nvim_win_get_config(other)
    if other ~= win and config.relative == "" and not config.external then
      return api.nvim_win_close(win, true)
    end
  end
  -- The editor pane may have been closed while the chat was open. Do not
  -- quit Neovim or leave a stale chat buffer in the last ordinary window.
  if not fallback or not api.nvim_buf_is_valid(fallback) or vim.bo[fallback].buftype ~= "" then
    fallback = api.nvim_create_buf(true, false)
  end
  if not restore_options(win) then
    -- A user-created split may have inherited this pane's options.
    api.nvim_win_call(win, function()
      vim.cmd("setlocal winbar< statusline< winhighlight< winfixheight< number< relativenumber< signcolumn< foldcolumn< statuscolumn< colorcolumn< list< spell< wrap< linebreak< breakindent< scrolloff< sidescrolloff<")
    end)
  end
  api.nvim_win_set_buf(win, fallback)
end

function M.right(buf, width)
  width = math.max(1, math.min(width or math.max(32, math.floor(vim.o.columns * 0.45)), vim.o.columns - 20))
  return api.nvim_open_win(buf, false, { split = "right", win = -1, width = width })
end

function M.header(buf, transcript)
  -- A winbar is only one row. Give the model and title a fixed split so
  -- neither row consumes space in the scrollable transcript buffer.
  local win = api.nvim_open_win(buf, false, {
    split = "above", win = transcript, height = 1, focusable = false, mouse = false,
  })
  M.configure(win, "ChatPreviewTitle", false)
  M.set_options(win, { winfixheight = true, cursorline = false, statusline = "%#ChatPreviewFooter#%=" })
  return win
end

function M.input(buf, transcript)
  local height = math.min(8, math.max(2, api.nvim_win_get_height(transcript) - 5))
  local win = api.nvim_open_win(buf, true, { split = "below", win = transcript, height = height })
  M.set_options(win, { winfixheight = true })
  return win
end

-- Default to a bottom split for read-only views that need more than the side pane's width.
function M.details(buf, title, hint, right)
  local win
  if right then
    local width = math.min(36, math.max(27, math.floor(vim.o.columns * 0.30)))
    win = M.right(buf, width)
    api.nvim_set_current_win(win)
  else
    local height = math.min(18, math.max(3, math.floor(vim.o.lines / 3)))
    win = api.nvim_open_win(buf, true, { split = "below", win = -1, height = height })
  end
  M.configure(win, "Normal", true)
  api.nvim_set_hl(0, "AgentChatDetailTitle", { default = true, link = "Title" })
  M.set_options(win, {
    winbar = M.bar(" " .. title .. " ", "AgentChatDetailTitle") .. "%<",
    statusline = M.bar(" " .. hint .. " ", "StatusLine") .. "%<",
  })
  return win
end

return M
