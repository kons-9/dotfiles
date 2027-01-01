local M = {}
local api = vim.api
local layout = require("agent_chat.ui.layout")
local project_context = require("agent_chat.integrations.project_context")
local tools = require("agent_chat.ui.tools")
local missing = "未報告"

local function present(value)
  return type(value) == "string" and value:match("%S") ~= nil
end

local function single(value)
  return present(value) and value:gsub("%c", " ") or missing
end

local function read_target(tool)
  local title = type(tool.title) == "string" and tool.title:lower()
  if tool.kind == "read" or title == "read" or title == "read_file" or title == "read_text_file" then
    return tool.target
  end
end

local function rows(snapshot, attachments)
  local usage = type(snapshot.usage) == "table" and snapshot.usage or {}
  local occupancy = tools.context_usage(usage)
  if occupancy ~= missing then occupancy = occupancy .. " tokens" end
  local lines = {
    "表示を開いた時点のスナップショットです。",
    "ACP に公開されない指示・システムプロンプト・選択された Skill・圧縮後の実プロンプトなどは確認できません。",
    "",
    "cwd: " .. single(snapshot.cwd),
    "モデル（バックエンド報告）: " .. single(usage.model),
    "コンテキスト使用量（バックエンド報告）: " .. occupancy,
  }
  local function section(title, values, empty)
    lines[#lines + 1] = ""
    lines[#lines + 1] = title
    local previous = #lines
    for _, value in ipairs(values) do
      if present(value) then lines[#lines + 1] = "  - " .. single(value) end
    end
    if #lines == previous then lines[#lines + 1] = "  " .. empty end
  end

  section("下書きの添付ラベル（未送信）", vim.tbl_map(function(attachment) return attachment.label end, attachments), "なし")

  local queued, sent, paths, seen = {}, {}, {}, {}
  for _, item in ipairs(snapshot.queue or {}) do vim.list_extend(queued, item.attachmentLabels or {}) end
  for _, message in ipairs(snapshot.messages or {}) do
    if message.role == "user" then vim.list_extend(sent, message.attachmentLabels or {}) end
    for _, tool in ipairs(message.tools or {}) do
      local path = read_target(tool)
      if present(path) and not seen[path] then
        paths[#paths + 1], seen[path] = path, true
      end
    end
  end
  section("送信キューの添付ラベル（待機中）", queued, "報告されたラベルなし")
  section("履歴の添付ラベル（送信済み）", sent, "報告されたラベルなし")
  local pi_paths = snapshot.backend == "pi" and snapshot.piContextPaths or nil
  local detected = snapshot.backend == "pi" and project_context.discover(snapshot.cwd) or nil
  if snapshot.backend == "pi" then
    section("プロジェクト指示（AGENTS.md など・AgentChat のローカル検出）", detected or {},
      detected and "検出なし（ファイルは追加送信しません）" or "未確認（作業ディレクトリを参照できません）")
  end
  section("プロジェクト指示（AGENTS.md など・バックエンドの自動読み込み）", pi_paths or {},
    pi_paths and "なし（Pi がターン開始時に報告）"
      or "未確認（読み込み状況の報告なし。上の添付や下の Read 履歴とは別です）")
  if pi_paths and #pi_paths > 0 then
    lines[#lines + 1] = "  Pi がターン開始時に報告したパスです。添付ではありません。"
  end
  if detected and pi_paths then
    local local_only, pi_only = project_context.diff(detected, pi_paths)
    if #local_only == 0 and #pi_only == 0 then
      section("照合（AgentChat のローカル検出 / Pi の報告）", {}, "一致（パスのみ）")
    else
      section("照合: AgentChat のローカル検出にのみあるパス", local_only, "なし")
      section("照合: Pi の報告にのみあるパス", pi_only, "なし")
      lines[#lines + 1] = "  Pi の設定や起動時点のファイル状態によって差が出ることがあります。"
    end
  end
  section("Read ツールの報告対象パス（読み取り履歴。現在のコンテキストを保証しません）", paths, "報告された対象パスなし")
  return lines
end

function M.open(snapshot, attachments)
  local lines = rows(snapshot, attachments)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  local ok, win = pcall(layout.details, buf, "AgentChat / セッションコンテキスト（スナップショット）", "Esc / q 閉じる")
  if not ok then
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
    vim.notify("AgentChat: セッションコンテキストを開けませんでした: " .. tostring(win), vim.log.levels.WARN)
    return
  end
  vim.bo[buf].filetype = "agent_chat_session_context"
  return { win = win, buf = buf }
end

return M
