local M = {}

local prefix = "[s:"

--- Sanitize a session ID into a short, safe tag for snapshot labels.
---@param session_id? string
---@return string?
function M.tag(session_id)
  if type(session_id) ~= "string" then return nil end
  local clean = session_id:gsub("[^%w._-]", "")
  if clean == "" then return nil end
  return clean:sub(1, 12)
end

--- Build a snapshot label that carries the owning session tag.
---@param session_id? string
---@param prompt? string
---@return string
function M.label(session_id, prompt)
  local tag = M.tag(session_id)
  local first = type(prompt) == "string" and prompt:gsub("%c", " "):match("^%s*(.-)%s*$") or ""
  if #first > 48 then first = first:sub(1, 48) .. "..." end
  local body = first ~= "" and first or "turn"
  if tag then
    return string.format("%s%s] %s", prefix, tag, body)
  end
  return "agent-chat: " .. body
end

--- Extract the session tag from a snapshot label, or nil if untagged.
---@param label? string
---@return string?
function M.parse_tag(label)
  if type(label) ~= "string" then return nil end
  return label:match("^%[s:([%w._-]+)%]")
end

--- Check whether a snapshot entry belongs to `session_id`.
---@param entry table
---@param session_id? string
---@return boolean
function M.belongs_to(entry, session_id)
  local expected = M.tag(session_id)
  if not expected or type(entry) ~= "table" then return false end
  return M.parse_tag(entry.label) == expected
end

--- Filter snapshot entries (newest first) to those created by `session_id`.
---@param snapshots table[]
---@param session_id? string
---@return table[]
function M.filter_for_session(snapshots, session_id)
  local result = {}
  for _, entry in ipairs(snapshots or {}) do
    if M.belongs_to(entry, session_id) then
      result[#result + 1] = entry
    end
  end
  return result
end

--- Detect snapshots created after `base_id` by *other* sessions (or external callers).
--- `snapshots` is expected newest-first (as returned by `ai_review.list_snapshots()`).
---@param snapshots table[]
---@param session_id? string
---@param base_id? string
---@return table[] interfering
function M.find_interfering(snapshots, session_id, base_id)
  if type(base_id) ~= "string" or base_id == "" or base_id == "HEAD" then
    return {}
  end
  local expected = M.tag(session_id)
  local base_ts = base_id:sub(1, 15)
  local interfering = {}
  for _, entry in ipairs(snapshots or {}) do
    if type(entry.id) == "string" and entry.id ~= base_id and entry.id:sub(1, 15) >= base_ts then
      local owner = M.parse_tag(entry.label)
      if owner ~= expected then
        interfering[#interfering + 1] = entry
      end
    end
  end
  return interfering
end

--- Compute file-level conflicts between the current worktree changes (against `base_id`)
--- and changes introduced by external/other-session activity.
---
--- When `interfering` snapshots exist after `base_id`, any file that changed between `base_id`
--- and the latest interfering snapshot (or was edited by another session and also exists in
--- current changes) is reported as conflicting.
---@param current_changes { repo_name?: string, path: string, status: string }[]
---@param external_paths table<string, boolean>
---@return { repo_name?: string, path: string, status: string }[] conflicts
function M.intersect_changes(current_changes, external_paths)
  local conflicts = {}
  for _, change in ipairs(current_changes or {}) do
    local has_repo = type(change.repo_name) == "string" and change.repo_name ~= ""
    local matched = has_repo
      and external_paths[change.repo_name .. "\n" .. (change.path or "")]
      or (not has_repo and external_paths[change.path])
    if matched then
      conflicts[#conflicts + 1] = change
    end
  end
  return conflicts
end

--- Build a structured prompt draft asking the AI to resolve the detected conflict
--- without blindly overwriting changes from other sessions.
---@param opts { base_id: string, base_label?: string, interfering: table[], conflicting_files: table[], all_changes: table[] }
---@return string[] lines
function M.conflict_prompt(opts)
  local lines = {
    "別セッション（または外部）の変更との競合を検知したため、自動 Undo を中止しました。",
    "以下の情報を確認し、別セッションの変更を壊さない形で、このセッションの変更だけを取り消す（または適切に統合する）修正案を作成・適用してください。",
    "",
    string.format("- 戻したい基準スナップショット: %s (%s)", opts.base_id, opts.base_label or opts.base_id),
    string.format("- 基準以降に割り込んだスナップショット (%d 件):", #(opts.interfering or {})),
  }
  for _, snap in ipairs(opts.interfering or {}) do
    lines[#lines + 1] = string.format("  - %s: %s", snap.id, snap.label or "")
  end
  lines[#lines + 1] = ""
  local targets = #(opts.conflicting_files or {}) > 0 and opts.conflicting_files or (opts.all_changes or {})
  local heading = #(opts.conflicting_files or {}) > 0
    and "- 競合しているファイル（両方で変更あり）:"
    or "- 基準スナップショットからの変更ファイル:"
  lines[#lines + 1] = heading
  for _, change in ipairs(targets) do
    local repo = change.repo_name and ("[" .. change.repo_name .. "] ") or ""
    lines[#lines + 1] = string.format("  - %s%s (%s)", repo, change.path, change.status or "?")
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "手順:"
  lines[#lines + 1] = "1. 各ファイルの現在の内容と、基準スナップショット（`git show refs/worktree/ai-review/snapshots/" .. opts.base_id .. ":<path>`）の差分を確認する。"
  lines[#lines + 1] = "2. 別セッションの変更を残しつつ、このセッションで行った不要な変更だけを安全に取り消す。"
  lines[#lines + 1] = "3. 判断に迷う箇所があれば、変更前に確認を求める。"
  return lines
end

return M
