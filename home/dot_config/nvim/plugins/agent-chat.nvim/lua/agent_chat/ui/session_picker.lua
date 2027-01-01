local M = {}
local api = vim.api
local keymaps = require("agent_chat.ui.keymap_hooks")
local layout = require("agent_chat.ui.layout")
local tools = require("agent_chat.ui.tools")
local pickers = {}
local status_ns = api.nvim_create_namespace("AgentChatSessionStatus")
local states = {
  running = { "▶ 実行中", "DiagnosticInfo" },
  unseen = { "● 未確認", "DiagnosticHint" },
  done = { "✓ 完了", "DiagnosticOk" },
  cancelled = { "■ 停止", "DiagnosticWarn" },
  error = { "✗ 失敗", "DiagnosticError" },
  history = { "≡ 履歴", "Comment" },
  idle = { "○ 待機中", "Comment" },
  unsent = { "○ 未送信", "Comment" },
}

local function shorten(text, width)
  if vim.fn.strchars(text) <= width then return text end
  return vim.fn.strcharpart(text, 0, width - 1) .. "…"
end

local function format_timestamp(value)
  if type(value) == "number" then
    return os.date("%m/%d %H:%M", math.floor(value / 1000))
  end
  if type(value) == "string" and value ~= "" then
    local month, day, hour, minute = value:match("^%d%d%d%d%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d)")
    if month then return month .. "/" .. day .. " " .. hour .. ":" .. minute end
    return value
  end
  return nil
end

local function model_label(item)
  local model = type(item.usage) == "table" and type(item.usage.model) == "string" and vim.trim(item.usage.model:gsub("%c", " ")) or ""
  if model ~= "" then
    -- Strip provider prefix (e.g. "google/gemini-4-neon" -> "gemini-4-neon").
    model = model:match("[^/]+$") or model
  end
  local base = model ~= "" and model or (item.backend == "opencode" and "OpenCode" or "Pi")
  return base .. tools.context_badge(item.usage)
end

local function compact_line(item)
  local ui = require("agent_chat")
  local last = item.lastTurn
  local state, unseen, timestamp = states.unsent, false, nil
  if item.busy then
    state = states.running
  elseif last then
    state = last.outcome == "cancelled" and states.cancelled
      or last.outcome == "error" and states.error
      or states.done
    unseen = ui.turn_unseen(item)
    timestamp = format_timestamp(last.finishedAt)
  elseif item.sessionId then
    state, timestamp = states.history, format_timestamp(item.updatedAt)
  elseif item.latestPrompt then
    state = states.idle
  end
  local badge = state[1]
  local unread = unseen and " ● 未確認" or ""
  local time = timestamp and timestamp ~= "" and (" " .. timestamp) or ""
  local title = ui.session_title(item)
  local latest = item.latestPrompt and vim.trim(item.latestPrompt:gsub("%c", " "))
  local backend = (item.backend == "opencode" and "OpenCode" or "Pi") .. tools.context_badge(item.usage)
  local name = shorten(title, 48)
  if latest and latest ~= "" and latest ~= title then name = name .. " ← " .. shorten(latest, 48) end
  return badge .. unread .. time .. ": " .. backend .. " " .. name, state[2], #badge, #unread
end

local function active_card_lines(item)
  local ui = require("agent_chat")
  local last = item.lastTurn
  local state, timestamp = states.unsent, nil
  if item.busy then
    state = states.running
  elseif last then
    timestamp = format_timestamp(last.finishedAt)
    if ui.turn_unseen(item) then
      state = states.unseen
    elseif last.outcome == "cancelled" then
      state = states.cancelled
    elseif last.outcome == "error" then
      state = states.error
    else
      state = states.done
    end
  elseif item.sessionId then
    state, timestamp = states.history, format_timestamp(item.updatedAt)
  elseif item.latestPrompt then
    state = states.idle
  end
  local badge = state[1]
  local time = timestamp and timestamp ~= "" and (" " .. timestamp) or ""
  local meta = badge .. time .. ": " .. model_label(item)
  local title = shorten(ui.session_title(item), 64)
  return meta, title, state[2], #badge
end

function M.focus(right)
  local by_mode = pickers[api.nvim_get_current_tabpage()]
  local existing = by_mode and by_mode[right and "active" or "workspace"]
  if not (existing and existing.alive()) then return false end
  api.nvim_set_current_win(existing.win)
  return true
end

function M.open(on_select, opts)
  opts = opts or {}
  local mode = opts.right and "active" or "workspace"
  local tab = api.nvim_get_current_tabpage()
  local origin = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local title = opts.right and "AgentChat Active" or "AgentChat セッション"
  local hint = opts.right and "Enter 開く" or "Enter 開く（履歴はコピー）"
  if opts.end_session then hint = hint .. " / d 終了" end
  local win = layout.details(buf, title, hint .. " / Ctrl+L 更新 / Esc・q 閉じる", opts.right)
  layout.set_options(win, { cursorline = true })
  local picker = { win = win, buf = buf }
  local card_mode = opts.right == true
  local items, item_rows, previous = {}, {}, {}

  function picker.alive() return layout.owns(win, buf) end

  local function index_at_row(row)
    local current = 1
    for i, start_row in ipairs(item_rows) do
      if row >= start_row then current = i else break end
    end
    return #items > 0 and current or nil
  end

  function picker.update(next_items, detail)
    if not picker.alive() then return end
    local cursor = api.nvim_win_get_cursor(win)
    local current_index = index_at_row(cursor[1])
    local selected = current_index and items[current_index] or nil
    items, item_rows = next_items, {}
    local lines, badges = {}, {}
    for i, item in ipairs(items) do
      local start_row = #lines + 1
      item_rows[i] = start_row
      if card_mode then
        local meta, title_line, hl, status_len = active_card_lines(item)
        lines[start_row] = meta
        lines[start_row + 1] = title_line
        badges[start_row] = { hl = hl, status_len = status_len, unread_len = 0 }
      else
        local line, hl, status_len, unread_len = compact_line(item)
        lines[start_row] = line
        badges[start_row] = { hl = hl, status_len = status_len, unread_len = unread_len }
      end
    end
    if detail then lines[#lines + 1] = detail:gsub("%c", " ") end
    if #lines == 0 then lines[1] = "セッションがありません。:AgentChatNew で開始できます" end
    -- Keep existing rows (and the cursor) when the history is appended.
    local prefix = 0
    while lines[prefix + 1] and lines[prefix + 1] == previous[prefix + 1] do prefix = prefix + 1 end
    api.nvim_buf_clear_namespace(buf, status_ns, prefix, -1)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, prefix, -1, false, vim.list_slice(lines, prefix + 1))
    vim.bo[buf].modifiable = false
    for row = prefix + 1, #lines do
      local badge = badges[row]
      if badge then
        api.nvim_buf_set_extmark(buf, status_ns, row - 1, 0, { end_col = badge.status_len, hl_group = badge.hl })
        if badge.unread_len and badge.unread_len > 0 then
          api.nvim_buf_set_extmark(buf, status_ns, row - 1, badge.status_len + 1, {
            end_col = badge.status_len + badge.unread_len, hl_group = "DiagnosticHint",
          })
        end
      end
    end
    previous = lines
    local last_item_end = #items > 0 and (item_rows[#items] + (card_mode and 1 or 0)) or 0
    if selected then
      for i, item in ipairs(items) do
        if (selected.id and selected.id == item.id) or (selected.sessionId and selected.sessionId == item.sessionId) then
          local target_row = item_rows[i]
          if target_row and target_row ~= cursor[1] then api.nvim_win_set_cursor(win, { target_row, 0 }) end
          break
        end
      end
    elseif last_item_end > 0 and cursor[1] > last_item_end then
      api.nvim_win_set_cursor(win, { item_rows[#items], 0 })
    end
  end

  local function close()
    layout.dismiss(win, buf)
    if api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
  end

  local function selected_item()
    local row = api.nvim_win_get_cursor(win)[1]
    for i, start_row in ipairs(item_rows) do
      if row == start_row or (card_mode and row == start_row + 1) then return items[i] end
    end
    return nil
  end

  local function move(direction)
    if #items == 0 then return end
    local row = api.nvim_win_get_cursor(win)[1]
    local current = index_at_row(row) or 1
    if direction > 0 and current >= #items then return end
    if direction < 0 and current <= 1 and row == item_rows[1] then return end
    local target = math.max(1, math.min(current + direction * vim.v.count1, #items))
    local target_row = item_rows[target]
    if target_row and target_row ~= row then api.nvim_win_set_cursor(win, { target_row, 0 }) end
  end

  keymaps.apply("workspace_sessions", buf, {
    close = close,
    refresh = opts.refresh,
    next_session = function() move(1) end,
    previous_session = function() move(-1) end,
    end_session = opts.end_session and function()
      local item = selected_item()
      if item then opts.end_session(item) end
    end,
    open_session = function()
      local item = selected_item()
      if not item then return end
      close()
      on_select(item)
    end,
  })
  local by_mode = pickers[tab] or {}
  by_mode[mode] = picker
  pickers[tab] = by_mode
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf, once = true, callback = function()
      if by_mode[mode] ~= picker then return end
      by_mode[mode] = nil
      if not next(by_mode) then pickers[tab] = nil end
    end,
  })
  return picker
end

return M
