-- Pi の ACP チャット表示カスタマイズ:
-- 1. winbar（累計トークン・使用率・コスト）と各返信直下の仮想行（1ターン増分）
-- 2. pi-subagents の依頼・進捗・呼び出し単位のコストをツール行に表示
-- 3. チャット入力 split（codecompanion_chat_input）の高さ固定
local M = {}

local connections = setmetatable({}, { __mode = "kv" }) -- アダプター -> 接続（GC 対象になるよう弱参照）
local usage = setmetatable({}, { __mode = "k" }) -- 接続 -> 最新の usage_update
local turn_baseline = setmetatable({}, { __mode = "k" }) -- 接続 -> ターン開始時点の { session_id, used, usd }

-- 環境変数 PI_USD_JPY_RATE から為替レートを取得（未設定・不正値なら 150 円）
local function get_usd_jpy_rate()
  local rate = tonumber(vim.env.PI_USD_JPY_RATE)
  return (rate and rate > 0 and rate < math.huge) and rate or 150
end

-- トークン数を 127.6k / 1000k のような短縮表記に整形する
local function format_tokens_short(n)
  if type(n) ~= "number" then
    return "0"
  end
  if n < 1000 then
    return tostring(math.floor(n))
  end
  local k = n / 1000
  -- 小数点第1位が 0 なら整数表記（例: 1000.0k -> 1000k）にする
  local s = string.format("%.1f", k):gsub("%.0$", "")
  return s .. "k"
end

-- USD 金額を "$12.34/1851円" 形式に整形する（prefix に "+" などを付けられる）
local function format_cost_short(usd, prefix)
  prefix = prefix or ""
  if type(usd) ~= "number" then
    return prefix .. "$—/—円"
  end
  local jpy = usd * get_usd_jpy_rate()
  return string.format("%s$%.2f/%.0f円", prefix, usd, jpy)
end

-- usage_update から USD 金額を取り出す
local function extract_usd(update)
  local cost = update and update.cost
  if type(cost) == "table" and cost.currency == "USD" and type(cost.amount) == "number" then
    return cost.amount
  end
  return nil
end

-- 表示中のチャットウィンドウの winbar を再描画する
local function redraw_chat_winbar(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.schedule(function()
    local cc = package.loaded.codecompanion
    local chat = cc and cc.buf_get_chat(bufnr)
    if chat and chat.ui then
      local ok, title_ui = pcall(require, "codecompanion.interactions.chat.ui.title")
      if ok and type(title_ui.refresh) == "function" then
        pcall(title_ui.refresh, chat.ui)
      end
    end
  end)
end

-- pi-subagents の実行結果から agent · model ラベル配列を作る
local function subagent_labels(results)
  local items, seen = {}, {}
  if type(results) ~= "table" then
    return items
  end
  for _, result in ipairs(results) do
    if type(result) == "table" and type(result.agent) == "string" and type(result.model) == "string" then
      local agent, model = result.agent, result.model
      if agent ~= "" and model ~= "" and not (agent .. model):find("%c") then
        local label = agent .. " · " .. model
        if not seen[label] then
          table.insert(items, label)
          seen[label] = true
        end
      end
    end
  end
  return items
end

local function short_text(value, limit)
  if type(value) ~= "string" then
    return nil
  end
  local text = vim.trim(value:gsub("[%c%s]+", " "))
  if text == "" then
    return nil
  end
  return vim.fn.strchars(text) > limit and vim.fn.strcharpart(text, 0, limit - 1) .. "…" or text
end

local function subagent_summary(call)
  if type(call) ~= "table" or type(call.title) ~= "string" or not call.title:match("^subagent[_%w]*$") then
    return nil
  end
  local details = type(call.rawOutput) == "table" and call.rawOutput.details
  details = type(details) == "table" and details or {}
  local input = type(call.rawInput) == "table" and call.rawInput or {}
  local progress = type(details.progress) == "table" and details.progress or {}
  local results = type(details.results) == "table" and details.results or {}
  local live
  if call.status == "in_progress" then
    for _, item in ipairs(progress) do
      if type(item) == "table" and item.status == "running"
        and (not live or (tonumber(item.progressUpdatedAt or item.lastActivityAt) or 0)
          > (tonumber(live.progressUpdatedAt or live.lastActivityAt) or 0))
      then
        live = item
      end
    end
  end

  local result = type(results[1]) == "table" and results[1] or {}
  local request = input.tasks or input.chain
  local first_request = type(request) == "table" and type(request[1]) == "table" and request[1] or {}
  local subject = live or result
  local labels = subagent_labels(results)
  local agent = short_text(subject.agent or input.agent or first_request.agent, 24)
  local model = short_text(subject.model or input.model, 30)
  local label = agent and model and (agent .. " · " .. model) or agent or model
  if not live and #labels > 0 then
    label = labels[1] .. (#labels > 1 and (" +" .. (#labels - 1)) or "")
  end
  local task = short_text(subject.task or input.task or first_request.task, 55)
  local activity = live and short_text(live.progressText or live.currentTool, 48)
  local cost = type(details.totalCost) == "table" and details.totalCost.costUsd
  if type(cost) ~= "number" and type(details.totalChildUsage) == "table" then
    cost = details.totalChildUsage.cost
  end
  if type(cost) ~= "number" and #results == 1 and type(result.usage) == "table" then
    cost = result.usage.cost
  end

  label = short_text(label, 48)
  local parts = { label and "Subagent: " .. label or "Subagent" }
  if type(cost) == "number" and cost >= 0 and cost < math.huge then
    parts[#parts + 1] = string.format("$%.4f / %.2f円", cost, cost * get_usd_jpy_rate())
  end
  if activity then
    parts[#parts + 1] = activity
  end
  if task and task ~= activity then
    parts[#parts + 1] = task
  end
  if #parts > 1 or label then
    return table.concat(parts, " · ")
  end
end

-- 右上（winbar）用のステータス文字列を組み立てる
-- 例: "gemini-4-neon/medium, 127.6k/1000k(12.8%), $0.12/18円"
function M.format_winbar(metadata)
  local raw_title = (metadata and metadata.title) or "CodeCompanion.nvim"
  -- タイトルが長い場合でも右側の情報が隠れないよう省略する
  if vim.fn.strchars(raw_title) > 20 then
    raw_title = vim.fn.strcharpart(raw_title, 0, 20) .. "…"
  end
  local title = raw_title:gsub("%%", "%%%%")

  local raw_model = (metadata and metadata.adapter and metadata.adapter.model)
    or (metadata and metadata.config_options and metadata.config_options.model and metadata.config_options.model.current)
  -- プロバイダ接頭辞（例: github-copilot/）を除いて短縮表示する
  local model = raw_model and (raw_model:match("[^/]+$") or raw_model)
    or (metadata and metadata.adapter and metadata.adapter.name)
    or "CodeCompanion"

  local effort = metadata
    and metadata.config_options
    and metadata.config_options.thought_level
    and metadata.config_options.thought_level.current

  local head = effort and (model .. "/" .. effort) or model
  local parts = { head }

  -- ACP 接続のときだけ metadata から対応する接続の最新 usage_update を引く
  local conn
  if metadata and metadata.adapter and metadata.adapter.type == "acp" then
    local cc = package.loaded.codecompanion
    if cc then
      for bufnr, meta in pairs(_G.codecompanion_chat_metadata or {}) do
        if meta == metadata then
          local chat = cc.buf_get_chat(bufnr)
          conn = chat and chat.acp_connection
          break
        end
      end
    end
  end
  local last = conn and usage[conn]
  if last and last.session_id == conn.session_id and last.update then
    local used = last.update.used
    local size = last.update.size
    if type(used) == "number" and type(size) == "number" and size > 0 then
      table.insert(
        parts,
        string.format("%s/%s(%.1f%%)", format_tokens_short(used), format_tokens_short(size), 100 * used / size)
      )
    end
    local usd = extract_usd(last.update)
    if usd then
      table.insert(parts, format_cost_short(usd))
    end
  elseif metadata and type(metadata.tokens) == "number" and metadata.tokens > 0 then
    table.insert(parts, format_tokens_short(metadata.tokens))
  end

  local info = table.concat(parts, ", "):gsub("%%", "%%%%")
  return string.format("%%#CodeCompanionChatHeader# %s%%*%%=%%#Comment#%s ", title, info)
end

-- CodeCompanion の display.chat.token_count から呼ばれるフォーマッター（1ターンあたりの増分を返す）
function M.format(tokens, adapter)
  local conn = adapter and connections[adapter]
  local last = conn and usage[conn]
  if not conn or not last or last.session_id ~= conn.session_id or not last.update then
    return string.format("%s tokens", format_tokens_short(tokens))
  end

  local cur_used = type(last.update.used) == "number" and last.update.used or tokens
  local cur_usd = extract_usd(last.update)
  local base = turn_baseline[conn]

  local delta_tokens = cur_used
  local delta_usd = cur_usd
  if base and base.session_id == conn.session_id then
    delta_tokens = math.max(0, cur_used - (base.used or 0))
    if cur_usd and base.usd then
      delta_usd = math.max(0, cur_usd - base.usd)
    end
  end

  -- 次ターンに備えて基準値を最新値へ進める
  turn_baseline[conn] = {
    session_id = conn.session_id,
    used = cur_used,
    usd = cur_usd or 0,
  }

  local text = string.format("+%s tokens", format_tokens_short(delta_tokens))
  if delta_usd then
    text = text .. ", " .. format_cost_short(delta_usd, "+")
  end
  return text
end

-- 各返信の末尾行の直下に、そのターン分の増分を仮想行（virt_lines）として表示する
local function patch_token_display()
  local ok, cc_tokens = pcall(require, "codecompanion.utils.tokens")
  if not ok or cc_tokens._pi_next_line_patched then
    return
  end
  cc_tokens._pi_next_line_patched = true

  local orig_display = cc_tokens.display
  cc_tokens.display = function(args)
    local bufnr = args and args.bufnr
    if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) or not args.token_str then
      return orig_display(args)
    end

    -- バッファ末尾から遡って最後の非空行（最新返信の最終行）を探す
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    local target_row = math.max(line_count - 1, 0)
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, line_count, false)
    for i = line_count, 1, -1 do
      if lines[i] and lines[i]:match("%S") then
        target_row = i - 1
        break
      end
    end

    -- 過去の返信の増分は残しつつ、同じ行に既にある extmark だけ重複防止で置き換える
    local existing = vim.api.nvim_buf_get_extmarks(bufnr, args.ns_id, { target_row, 0 }, { target_row, -1 }, {})
    for _, mark in ipairs(existing) do
      vim.api.nvim_buf_del_extmark(bufnr, args.ns_id, mark[1])
    end

    -- 返信の次の行として仮想行（virt_lines）を差し込む
    vim.api.nvim_buf_set_extmark(bufnr, args.ns_id, target_row, 0, {
      virt_lines = {
        { { args.token_str, "CodeCompanionChatTokens" } },
      },
      priority = 110,
    })
  end
end

local function patch_subagent_tool_display()
  if M._subagent_patched then
    return
  end
  M._subagent_patched = true

  local formatter = require("codecompanion.interactions.chat.acp.formatters")
  local escape = require("codecompanion.utils.markdown").escape_formatting
  local format_tool = formatter.tool_message
  formatter.tool_message = function(opts)
    local message = format_tool(opts)
    if opts.adapter.name == "pi" then
      local summary = subagent_summary(opts.tool_call)
      if summary then
        -- Render task and progress text literally, just like CodeCompanion's default summaries.
        message.summary = escape(summary)
      end
    end
    return message
  end
end

local function get_input_height()
  local ok, cc_config = pcall(require, "codecompanion.config")
  local height = ok
    and cc_config.display
    and cc_config.display.chat
    and cc_config.display.chat.input
    and cc_config.display.chat.input.height
  return type(height) == "number" and height >= 1 and height or nil
end

local function patch_input_height()
  local ok, input_ui = pcall(require, "codecompanion.interactions.chat.ui.input")
  if not ok or input_ui._pi_fixed_height_patched then
    return
  end
  input_ui._pi_fixed_height_patched = true

  -- チャット終了時やレイアウト変更時の一時的な高さ変化を次回オープンへ引き継がない
  input_ui._remember_height = function(self)
    local height = get_input_height()
    if height then
      self.height = height
    end
  end
end

-- ターン見出し（## Me / ## CodeCompanion）をまたぐ未閉じコードフェンスを閉じ、
-- ハイライト崩れがそのターン内に収まるようにする。
local function close_unclosed_fences(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local out = {}
  local changed = false
  local fence_char, fence_len = nil, nil

  local function is_turn_heading(line)
    return line == "## Me" or line:match("^## CodeCompanion%f[%s%(]") ~= nil
  end

  for _, line in ipairs(lines) do
    if fence_char and is_turn_heading(line) then
      out[#out + 1] = string.rep(fence_char, fence_len)
      out[#out + 1] = ""
      fence_char, fence_len = nil, nil
      changed = true
    end

    if not fence_char then
      local ticks = line:match("^%s*(`%`%`+)")
      local tildes = not ticks and line:match("^%s*(~~~+)")
      if ticks then
        fence_char, fence_len = "`", #ticks
      elseif tildes then
        fence_char, fence_len = "~", #tildes
      end
      out[#out + 1] = line
    else
      local close = fence_char == "`" and line:match("^%s*(`%`%`+)%s*$") or line:match("^%s*(~~~+)%s*$")
      if close and #close >= fence_len then
        fence_char, fence_len = nil, nil
      end
      out[#out + 1] = line
    end
  end

  if fence_char then
    out[#out + 1] = string.rep(fence_char, fence_len)
    changed = true
  end

  if changed then
    local was_mod = vim.bo[bufnr].modifiable
    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, out)
    vim.bo[bufnr].modifiable = was_mod
  end
end

-- ストリーミング追記でズレた Treesitter ハイライトと render-markdown を再パースして修復する
local function refresh_chat_highlight(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if vim.bo[bufnr].filetype ~= "codecompanion" then
    return
  end
  close_unclosed_fences(bufnr)
  pcall(vim.treesitter.stop, bufnr)
  pcall(vim.treesitter.start, bufnr, "markdown")
  local ok_parser, parser = pcall(vim.treesitter.get_parser, bufnr, "markdown")
  if ok_parser and parser then
    pcall(function()
      parser:parse(true)
    end)
  end
  local ok_rm, rm = pcall(require, "render-markdown")
  if ok_rm and type(rm.render) == "function" then
    pcall(rm.render, { buf = bufnr })
  end
end

-- ACP 接続イベント・送信イベントを監視し、使用量・コストと subagent モデル表示を更新する
function M.setup()
  patch_token_display()
  patch_subagent_tool_display()
  patch_input_height()
  local group = vim.api.nvim_create_augroup("PiChatDisplay", { clear = true })

  -- 応答完了・セッション復元後に Treesitter ハイライトを再パースして色崩れを防ぐ
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = { "CodeCompanionChatDone", "ACPChatRestored" },
    callback = function(ev)
      local bufnr = ev.data and ev.data.bufnr
      vim.schedule(function()
        if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
          refresh_chat_highlight(bufnr)
        else
          for _, buf in ipairs(vim.api.nvim_list_bufs()) do
            if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "codecompanion" then
              refresh_chat_highlight(buf)
            end
          end
        end
      end)
    end,
  })

  vim.api.nvim_create_user_command("CodeCompanionRefreshHighlight", function()
    refresh_chat_highlight(vim.api.nvim_get_current_buf())
  end, { desc = "Re-parse Treesitter highlight in CodeCompanion chat" })

  -- botright split（ToggleTerm 等）の開閉や端末リサイズで winfixheight でも崩れる入力欄の高さを戻す
  local restoring_input_height = false
  local function restore_input_height(wins)
    if restoring_input_height then
      return
    end
    local target = get_input_height()
    if not target then
      return
    end
    restoring_input_height = true
    pcall(function()
      for _, win in ipairs(wins) do
        if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_config(win).relative == "" then
          local buf = vim.api.nvim_win_get_buf(win)
          if vim.bo[buf].filetype == "codecompanion_chat_input" and vim.api.nvim_win_get_height(win) ~= target then
            pcall(vim.api.nvim_win_set_height, win, target)
          end
        end
      end
    end)
    restoring_input_height = false
  end

  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = function()
      local wins = vim.v.event and vim.v.event.windows
      if type(wins) == "table" then
        restore_input_height(wins)
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      restore_input_height(vim.api.nvim_tabpage_list_wins(0))
    end,
  })

  -- セッション一覧などの split を閉じた直後は、空いた高さが入力欄に割り当てられることがある。
  -- WinClosed はレイアウトの再計算前に発火するため、閉じ終わってから高さを戻す。
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local win = tonumber(ev.match)
      if not win or vim.api.nvim_win_get_config(win).relative ~= "" then
        return
      end
      local tab = vim.api.nvim_win_get_tabpage(win)
      vim.schedule(function()
        if vim.api.nvim_tabpage_is_valid(tab) then
          restore_input_height(vim.api.nvim_tabpage_list_wins(tab))
        end
      end)
    end,
  })

  -- メッセージ送信直前の累計値をターン開始基準として記録する
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "CodeCompanionChatSubmitted",
    callback = function(ev)
      local bufnr = ev.data and ev.data.bufnr
      local cc = package.loaded.codecompanion
      local chat = bufnr and cc and cc.buf_get_chat(bufnr)
      local conn = chat and chat.acp_connection
      if not conn or not conn.session_id then
        return
      end
      local last = usage[conn]
      if last and last.session_id == conn.session_id and last.update then
        turn_baseline[conn] = {
          session_id = conn.session_id,
          used = last.update.used or 0,
          usd = extract_usd(last.update) or 0,
        }
      else
        -- 新規セッションの1ターン目は 0 を基準値にし、初回 usage_update の増分が +0 にならないようにする
        turn_baseline[conn] = {
          session_id = conn.session_id,
          used = 0,
          usd = 0,
        }
      end
    end,
  })

  -- ACP 接続時に usage_update をフックして累計値と winbar を最新化する
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "CodeCompanionACPConnected",
    callback = function(ev)
      local bufnr = ev.data and ev.data.bufnr
      local chat = bufnr and require("codecompanion").buf_get_chat(bufnr)
      local adapter = chat and chat.adapter
      local conn = chat and chat.acp_connection
      -- ACP アダプター以外、またはすでにフック済みの接続はスキップする
      if not conn or not adapter or adapter.type ~= "acp" then
        return
      end
      if connections[adapter] == conn then
        return
      end
      connections[adapter] = conn

      -- CodeCompanion はトークンフォーマッターに `used` のみを渡すため、
      -- ディスパッチ処理は変えずにこの Pi 接続から他の usage 項目を取得する。
      local dispatch = conn.handle_incoming_request_or_notification
      function conn:handle_incoming_request_or_notification(message)
        local params = type(message) == "table" and message.method == "session/update" and message.params
        local update = type(params) == "table" and params.update
        -- 現在セッションの有効な usage_update だけを最新値として保持する
        if self.session_id and type(update) == "table" and params.sessionId == self.session_id
          and update.sessionUpdate == "usage_update" and type(update.used) == "number"
          and type(update.size) == "number" and update.size > 0
        then
          usage[self] = { session_id = params.sessionId, update = update }
          -- セッション切り替え直後・復元直後の初回値があれば基準値を初期化する
          local base = turn_baseline[self]
          if not base or base.session_id ~= params.sessionId then
            turn_baseline[self] = {
              session_id = params.sessionId,
              used = update.used,
              usd = extract_usd(update) or 0,
            }
          end
          -- 右上（winbar）の累計・使用率をリアルタイムに再描画する
          redraw_chat_winbar(bufnr)
        end
        return dispatch(self, message)
      end
    end,
  })
end

return M
