local M = {}
local api = vim.api
local keymaps = require("agent_chat.ui.keymap_hooks")
local layout = require("agent_chat.ui.layout")
local ns = api.nvim_create_namespace("agent_chat_tools")
local missing = "未報告"

local function present(value)
  return type(value) == "string" and value:match("%S") ~= nil
end

local function single(value)
  return present(value) and value:gsub("%c", " ") or missing
end

local function amount_valid(amount)
  return type(amount) == "number" and amount >= 0 and amount < math.huge
end

local function amount_text(amount)
  return amount > 0 and amount < 0.000001 and ("%.3g"):format(amount) or ("%.6f"):format(amount)
end

function M.cost(value)
  if type(value) ~= "table" or not amount_valid(value.amount) or not present(value.currency) then return missing end
  return single(value.currency) .. " " .. amount_text(value.amount)
end

local function usd_jpy_rate()
  local rate = tonumber(vim.env.PI_USD_JPY_RATE)
  return amount_valid(rate) and rate > 0 and rate or 150
end

local function receipt(value)
  if type(value) ~= "table" or value.currency ~= "USD" or not amount_valid(value.amount) then return M.cost(value) end
  local usd = "$" .. amount_text(value.amount)
  local yen = value.amount * usd_jpy_rate()
  if not amount_valid(yen) then return usd end
  local estimate = yen > 0 and yen < 0.01 and "約0.01円未満" or ("約%.2f円"):format(yen)
  return usd .. " · " .. estimate
end

local token_keys = { "input", "output", "cacheRead", "cacheWrite" }

local function token_label(usage)
  local count = 0
  for _, key in ipairs(token_keys) do
    local value = usage and usage[key]
    if not amount_valid(value) or value % 1 ~= 0 then return "tokens 未報告" end
    count = count + value
  end
  return ("%.0f"):format(count):reverse():gsub("(%d%d%d)", "%1,"):gsub(",$", ""):reverse() .. " tokens"
end

local function token_count(value, min, compact)
  if not amount_valid(value) or value < min or value % 1 ~= 0 then return nil end
  if compact and value >= 1000 then
    local units = value >= 1000000 and 1000000 or 1000
    return ("%.1f"):format(value / units):gsub("%.0$", "") .. (units == 1000 and "k" or "M")
  end
  return ("%.0f"):format(value)
end

function M.context_usage(usage, compact)
  usage = type(usage) == "table" and usage or {}
  local used, size = token_count(usage.used, 0, compact), token_count(usage.size, 1, compact)
  if not used and not size then return missing end
  local result = (used or missing) .. "/" .. (size or missing)
  if used and size then result = result .. ("(%.0f%%)"):format(100 * (usage.used / usage.size)) end
  return result
end

function M.context_badge(usage)
  if type(usage) ~= "table" then return "" end
  local used, size = token_count(usage.used, 0, true), token_count(usage.size, 1, true)
  if not used and not size then return "" end
  if used and size then used = ("%.0f%%"):format(100 * (usage.used / usage.size)) end
  return "(" .. (used or "?") .. "/" .. (size or "?") .. ")"
end

function M.usage(usage)
  usage = type(usage) == "table" and usage or {}
  local context = M.context_usage(usage)
  return "モデル " .. single(usage.model) .. "  ·  セッション報告額 " .. receipt(usage.cost)
    .. (context ~= missing and ("  ·  コンテキスト " .. context) or "")
end

local function compact_cost(cost)
  if type(cost) ~= "table" or cost.currency ~= "USD" or not amount_valid(cost.amount) then return M.cost(cost) end
  local amount = cost.amount
  return "$" .. ((amount == 0 or amount >= 0.01) and ("%.2f"):format(amount) or ("%.3g"):format(amount))
end

local function usd_amount(cost)
  return type(cost) == "table" and cost.currency == "USD" and amount_valid(cost.amount) and cost.amount or nil
end

local function verified_breakdown(breakdown, reported)
  if type(breakdown) ~= "table" or breakdown.currency ~= "USD"
      or not amount_valid(breakdown.main) or not amount_valid(breakdown.sub) then return end
  local total = breakdown.main + breakdown.sub
  if not amount_valid(total) then return end
  if reported ~= nil then
    local acp = usd_amount(reported)
    if not acp or math.abs(total - acp) > math.max(1e-12, acp * 1e-9) then return end
  end
  return { amount = total, currency = "USD" }, { amount = breakdown.main, currency = "USD" },
    { amount = breakdown.sub, currency = "USD" }
end

function M.turn_cost_label(cost)
  local value = compact_cost(cost)
  local amount = usd_amount(cost)
  local yen = amount and amount * usd_jpy_rate()
  if amount_valid(yen) then
    value = value .. (yen > 0 and yen < 0.01 and "(<0.01円)" or ("(約%.2f円)"):format(yen))
  end
  return "turn: " .. value
end

function M.header_fields(snapshot)
  local usage = snapshot and snapshot.usage or {}
  local model = present(usage.model) and single(usage.model) or "モデル " .. missing
  if not snapshot then return { model } end
  local total, main, sub = verified_breakdown(snapshot.costBreakdown, usage.cost)
  total = total or usage.cost
  local all = compact_cost(total)
  local amount = usd_amount(total)
  local yen = amount and amount * usd_jpy_rate()
  if amount_valid(yen) then
    all = all .. (yen > 0 and yen < 0.01 and "(<0.01円)" or ("(約%.2f円)"):format(yen))
  end
  return { model, "all: " .. all, "main: " .. compact_cost(main), "sub: " .. compact_cost(sub),
    "tokens: " .. M.context_usage(usage, true) }
end

local groups = {
  completed = "DiagnosticOk", done = "DiagnosticOk", success = "DiagnosticOk",
  failed = "DiagnosticError", error = "DiagnosticError",
  running = "DiagnosticInfo", in_progress = "DiagnosticInfo", cancelled = "DiagnosticWarn",
}

local activity_labels = { status = "状態", activeTool = "実行中", tool = "実行済み" }

local kinds = { read = "Read", edit = "Edit", delete = "Delete", move = "Move", search = "Search",
  execute = "Execute", think = "Think", fetch = "Fetch" }

local aliases = {
  read_file = "Read", read_text_file = "Read",
  edit_file = "Edit", write = "Edit", write_file = "Edit", write_text_file = "Edit", apply_patch = "Edit", str_replace = "Edit",
}

local function summary_title(tool)
  local title = single(tool.title or tool.kind or "Tool")
  local lower = title:lower()
  local name = (lower == "powershell" or lower == "pwsh") and "PowerShell"
    or kinds[tool.kind] or kinds[lower] or aliases[lower] or title
  if present(tool.command) then return name .. " - " .. tool.command:gsub("%c+", " ") end
  if (name == "Read" or name == "Edit") and present(tool.target) then return name .. " - " .. single(tool.target) end
  return name
end

local function child_title(child)
  local pending = child.status == "running" or child.status == "pending" or child.status == "active"
  local cost, tokens = receipt(child.cost), token_label(child.usage)
  if pending then
    if cost == missing then cost = "料金待ち" end
    if tokens == "tokens 未報告" then tokens = "tokens 待ち" end
  end
  return "SubAgent - " .. single(child.model) .. " · " .. cost .. " · " .. tokens
end

-- Both the transcript and the history pane use the same fold rows. The caller
-- supplies its own expansion state, kept per message through ACP updates.
function M.fold_rows(tool_list, expanded)
  local rows = {}
  expanded = expanded or {}
  local tool_index
  local function emit(text, hl, depth, key)
    rows[#rows + 1] = { text = text, hl = hl, depth = depth, key = key, tool_index = tool_index }
  end
  local function body(label, text, depth)
    emit(label, "ChatPreviewActivity", depth)
    for _, line in ipairs(vim.split(present(text) and text or missing, "\n", { plain = true })) do
      emit(line:gsub("[%z\r]", ""), "ChatPreviewMuted", depth + 1)
    end
  end
  local function head(title, status, depth, key)
    local suffix = present(status) and not ({ completed = true, done = true, success = true })[status] and (" · " .. single(status)) or ""
    emit((expanded[key] and "v " or "> ") .. title .. suffix, groups[status] or "ChatPreviewActivity", depth, key)
    return expanded[key]
  end
  local function child_details(child, depth)
    emit(single(child.agent or child.id) .. "  [" .. single(child.status) .. "]", groups[child.status] or "ChatPreviewAgent", depth)
    if present(child.effort) then emit("推論設定: " .. single(child.effort), "ChatPreviewMuted", depth) end
    if child.requestedModel and child.requestedModel ~= child.model then
      emit("指定モデル: " .. single(child.requestedModel), "ChatPreviewMuted", depth)
    end
    if child.usage then
      local parts = {}
      for _, key in ipairs({ "input", "output", "cacheRead", "cacheWrite", "turns" }) do
        if amount_valid(child.usage[key]) then parts[#parts + 1] = key .. " " .. child.usage[key] end
      end
      if #parts > 0 then emit("使用量: " .. table.concat(parts, " · "), "ChatPreviewMuted", depth) end
    end
    body("指示", child.task, depth)
    if present(child.lastTool) then
      emit("最後に報告された操作: " .. single(child.lastTool)
        .. (present(child.lastPath) and (" · " .. single(child.lastPath)) or ""), "ChatPreviewMuted", depth)
    end
    if #(child.activity or {}) > 0 then
      emit("作業経過（報告順）", "ChatPreviewActivity", depth)
      for _, step in ipairs(child.activity) do
        emit("• " .. (activity_labels[step.kind] or "報告") .. "  " .. single(step.text), "ChatPreviewMuted", depth + 1)
      end
    end
    if present(child.progress) then body("子が報告した進捗", child.progress, depth) end
    body("子が返した結果・説明", child.output, depth)
  end

  for i, tool in ipairs(tool_list or {}) do
    tool_index = i
    local id = tostring(tool.id or i)
    local key = #id .. ":" .. id
    local children = tool.subagents or {}
    local title = summary_title(tool)
    if #children == 1 then title = child_title(children[1]) end
    if #children > 1 then title = "SubAgent (" .. #children .. " 件)" end
    local status = #children == 1 and children[1].status or tool.status
    if head(title, status, 0, key) then
      if present(tool.title) and summary_title(tool) ~= tool.title and #children == 0 then
        emit(single(tool.title), "ChatPreviewMuted", 1)
      end
      emit("状態: " .. single(tool.status), "ChatPreviewMuted", 1)
      if tool.runId then emit("Run ID: " .. single(tool.runId), "ChatPreviewMuted", 1) end
      if tool.cost then emit("呼び出し報告額: " .. receipt(tool.cost), "ChatPreviewMuted", 1) end
      if #children == 1 then child_details(children[1], 1) end
      if #children > 1 then
        for j, child in ipairs(children) do
          local child_key = key .. "/" .. (child.id or j)
          if head(child_title(child) .. " · " .. single(child.agent or child.id), child.status, 1, child_key) then
            child_details(child, 2)
          end
        end
      end
      for _, item in ipairs(tool.details or {}) do body("ツール出力", item, 1) end
      if #children == 0 and #(tool.details or {}) == 0 then emit("詳細は未報告です。", "ChatPreviewMuted", 1) end
    end
  end
  return rows
end

local function tool_entries(snapshot, expanded)
  local rows, targets, marks, latest = {}, {}, {}, nil
  local function emit(text, hl)
    rows[#rows + 1] = text
    if hl then marks[#marks + 1] = { #rows - 1, #text, hl } end
  end
  emit("  " .. M.usage(snapshot.usage), "ChatPreviewAgent")
  emit("  セッション報告額に計上済みの子もいるため、子の額は二重に加算しません。", "ChatPreviewMuted")
  emit("  円は 1 USD = " .. usd_jpy_rate() .. " 円での概算です。", "ChatPreviewMuted")
  emit("")
  for i, message in ipairs(snapshot.messages or {}) do
    if #(message.tools or {}) > 0 then
      emit("  " .. single(message.time), "ChatPreviewMuted")
      for _, row in ipairs(M.fold_rows(message.tools, expanded[i])) do
        emit(string.rep("  ", row.depth + 1) .. row.text, row.hl)
        if row.key then
          targets[#rows] = { turn = i, key = row.key }
          if row.depth == 0 then latest = #rows end
        end
      end
      emit("")
    end
  end
  if not latest then emit("  このセッションにツール履歴はありません。", "ChatPreviewMuted") end
  return rows, targets, marks, latest
end

function M.open(snapshot)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local origin = api.nvim_get_current_win()
  local win = layout.details(buf, "AgentChat / 実行履歴", "Enter 展開 / 折りたたみ · Esc 閉じる")
  vim.bo[buf].filetype = "agent_chat_tools"
  local expanded, targets = {}, {}

  local function redraw(next_snapshot, initial)
    if not layout.owns(win, buf) then return end
    snapshot = next_snapshot
    local rows, row_targets, marks, latest = tool_entries(snapshot, expanded)
    targets = row_targets
    local pos = api.nvim_win_get_cursor(win)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, rows)
    vim.bo[buf].modifiable = false
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for _, mark in ipairs(marks) do
      api.nvim_buf_set_extmark(buf, ns, mark[1], 0, { end_col = mark[2], hl_group = mark[3] })
    end
    local row = initial and latest or math.min(pos[1], #rows)
    api.nvim_win_set_cursor(win, { row, math.min(pos[2], #rows[row]) })
  end
  redraw(snapshot, true)
  keymaps.apply("tools", buf, {
    toggle_fold = function()
      local target = targets[api.nvim_win_get_cursor(win)[1]]
      if not target then return end
      local folds = expanded[target.turn] or {}
      folds[target.key] = not folds[target.key] or nil
      expanded[target.turn] = folds
      redraw(snapshot)
    end,
    close = function()
      layout.dismiss(win, buf)
      if api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
    end,
  })
  return { win = win, buf = buf, update = redraw }
end

return M
