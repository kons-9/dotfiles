local M = {}
local api = vim.api
local ai_review = require("agent_chat.integrations.ai_review")
local context = require("agent_chat.integrations.buffer_context")
local ui = require("agent_chat")

local function warn(message)
  vim.notify(message, vim.log.levels.WARN, { title = "AgentChat" })
end

function M.attach_buffer(snapshot, diagnostics)
  local candidates = {}
  local root = context.canonical_root(snapshot.cwd)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].buflisted then
      local path = context.buffer_path(buf, snapshot.cwd, root)
      if path and (not diagnostics or #vim.diagnostic.get(buf) > 0) then
        candidates[#candidates + 1] = { buf = buf, path = path }
      end
    end
  end
  if #candidates == 0 then return warn("現在のワークスペースに添付できるバッファはありません") end
  table.sort(candidates, function(a, b) return a.path < b.path end)
  vim.ui.select(candidates, {
    prompt = diagnostics and "診断を添付" or "開いているファイルを添付",
    format_item = function(item) return item.path end,
  }, function(item)
    local active = ui.live_session()
    if not item or not active or active.id ~= snapshot.id then return end
    local attachment, err = context.buffer_attachment(item.buf, snapshot.cwd, diagnostics)
    if attachment then ui.attach(attachment) else warn(err) end
  end)
end

local function choose_config(snapshot)
  local choices = vim.tbl_filter(function(config)
    return config.type == "select" and (config.category == "model" or config.category == "thought_level" or config.id == "model")
  end, snapshot.configOptions or {})
  if #choices == 0 then return warn("このセッションは変更可能なモデル・推論設定を公開していません") end
  vim.ui.select(choices, {
    prompt = "モデル・推論設定",
    format_item = function(config) return config.name .. " · " .. tostring(config.currentValue) end,
  }, function(config)
    if not config then return end
    local values = {}
    for _, option in ipairs(config.options or {}) do
      if type(option.value) == "string" then values[#values + 1] = option
      elseif type(option.options) == "table" then vim.list_extend(values, option.options) end
    end
    vim.ui.select(values, {
      prompt = config.name,
      format_item = function(option)
        return (option.value == config.currentValue and "✓ " or "") .. (option.name or option.value)
      end,
    }, function(option)
      local active = ui.live_session()
      if not option or not active or active.id ~= snapshot.id or option.value == config.currentValue then return end
      require("agent_chat.integrations.broker_client").request("set_config", {
        session = snapshot.id, configId = config.id, value = option.value,
      }, function(err) if err then warn(err) end end)
    end)
  end)
end

function M.config()
  local snapshot = ui.live_session()
  if not snapshot then return warn("先に :AgentChat を開いてください") end
  return choose_config(snapshot)
end

function M.review_diff()
  if not ai_review.available() then return warn("差分レビューには ai-review.nvim が必要です") end
  local snapshot = ui.live_session()
  ui.hide_live() -- Give the editor's review UI the full workspace.
  ai_review.open_diff(snapshot and snapshot.id or nil, snapshot and { cwd = snapshot.cwd } or nil)
end

function M.review_snapshots()
  if not ai_review.available() then return warn("スナップショット選択には ai-review.nvim が必要です") end
  local snapshot = ui.live_session()
  ui.hide_live()
  ai_review.open_snapshots(snapshot and snapshot.id or nil, snapshot and { cwd = snapshot.cwd } or nil)
end

function M.review_undo_all()
  if not ai_review.available() then return warn("変更の Undo には ai-review.nvim が必要です") end
  local snapshot = ui.live_session()
  if not snapshot then
    ai_review.undo_session(nil)
    return
  end
  ai_review.undo_session(snapshot.id, {
    cwd = snapshot.cwd,
    on_conflict = function(prompt_lines, report)
      local count = #report.interfering
      local conflict_count = #report.conflicting_files
      local summary = conflict_count > 0
        and string.format("別セッションの変更と %d ファイルで競合しています（割り込み %d 件）", conflict_count, count)
        or string.format("基準スナップショット以降に別セッションのスナップショットが %d 件あります", count)
      vim.ui.select({
        "AI に競合解消の修正指示を下書きへ入れる（推奨）",
        "差分レビューで確認する",
        "キャンセル",
      }, { prompt = summary .. " — どうしますか？" }, function(choice)
        if choice == "AI に競合解消の修正指示を下書きへ入れる（推奨）" then
          ui.prepare_draft(prompt_lines,
            "競合解消の指示を下書きに入れました。確認後、Normal の Enter で AI に修正を依頼してください")
        elseif choice == "差分レビューで確認する" then
          M.review_diff()
        end
      end)
    end,
  })
end

function M.open()
  local snapshot = ui.live_session()
  local origin = api.nvim_get_current_win()
  local session = require("agent_chat.ui.sessions")
  local actions = not snapshot and {
    { "チャットを開く", session.open },
    { "新しいチャット", function() session.open(nil, true) end },
    { "セッション一覧", session.workspace_sessions },
    { "保存済み Pi セッションをコピーして開く", session.import_pi },
    { "差分レビューを開く", M.review_diff },
    { "スナップショットを選択 (AiReview)", M.review_snapshots },
    { "変更をスナップショット時点へ戻す (Undo)", M.review_undo_all },
    { "レビューコメント一覧", session.review_comments },
    { "ブローカーを再起動（セッション復元）", session.restart },
  } or {
    { "実行履歴を開く", ui.show_tools },
    { "Chronicle: このセッションを振り返る", ui.prepare_chronicle },
    { "セッションコンテキスト", function() ui.show_context(origin) end },
    { "セッションタイトルを変更", ui.rename },
    { "モデル・推論設定", function() choose_config(snapshot) end },
    { "開いているファイルを添付", function() M.attach_buffer(snapshot, false) end },
    { "診断を添付", function() M.attach_buffer(snapshot, true) end },
    { "差分レビューを開く", M.review_diff },
    { "スナップショットを選択 (AiReview)", M.review_snapshots },
    { "変更をスナップショット時点へ戻す (Undo)", M.review_undo_all },
    { "レビューコメント一覧", session.review_comments },
    { "レビューコメントを添付", session.review },
    { "承認・拒否を選択", function()
      local active = ui.live_session()
      if active and active.id == snapshot.id then session.permission(active) end
    end },
    { "別のセッションを開く", session.workspace_sessions },
    { "保存済み Pi セッションをコピーして開く", function() session.import_pi(nil, snapshot.cwd) end },
    { "ブローカーを再起動（セッション復元）", session.restart },
  }
  vim.ui.select(actions, { prompt = "AgentChat アクション", format_item = function(action) return action[1] end }, function(action)
    local active = ui.live_session()
    if action and (not snapshot or (active and active.id == snapshot.id)) then action[2]() end
  end)
end

return M
