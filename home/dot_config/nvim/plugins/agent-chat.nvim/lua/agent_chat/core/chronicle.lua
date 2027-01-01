local M = {}

M.command = "chronicle"

function M.is_command(text)
  local trimmed = text:gsub("^%s+", ""):match("^.*%S") or ""
  return trimmed == "/" .. M.command
end

M.completion = { name = M.command, description = "現在のセッションを振り返る下書きを作成（送信は手動）" }

function M.prompt()
  -- Deliberately use the current conversation instead of reading or copying on-disk transcripts.
  return {
    "Chronicle: このメッセージより前の、今見えているセッションだけを振り返ってください。",
    "ツールの呼び出し、別セッションやファイルの読み取り、ファイルの作成・編集は行わず、回答だけを返してください。",
    "",
    "1. 成果と残件: 何ができて、何がまだ確認できていないか。",
    "2. 認識違いと手戻り: 会話に根拠がある具体例と、その原因。見当たらない場合はそう明記してください。",
    "3. 次回への改善案: 依頼の伝え方、または AGENTS.md に追記する短い案。提案だけにとどめてください。",
    "",
    "観測できた事実と推測は分け、見えていない履歴については断定しないでください。秘密情報や長いコードは引用しないでください。",
  }
end

return M
