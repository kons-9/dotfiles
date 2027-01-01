local M = {}

local function session(action)
  return function() require("agent_chat.ui.sessions")[action]() end
end

function M.setup()
  local function map(mode, key, action, desc)
    vim.keymap.set(mode, key, action, { silent = true, desc = "AgentChat: " .. desc })
  end

  map({ "n", "x" }, "<leader>cc", session("toggle"), "チャット開閉")
  map({ "n", "x" }, "<leader>cn", "<cmd>AgentChatNew<CR>", "新しいチャット")
  map("n", "<leader>cs", session("active_sessions"), "Active セッション一覧（右側）")
  map("n", "<leader>cS", session("workspace_sessions"), "セッション一覧（履歴込み）")
  map({ "n", "x" }, "<leader>ca", "<cmd>AgentChatActions<CR>", "操作一覧")
  map("n", "<leader>co", function() require("agent_chat.ui.actions").config() end, "モデル・推論設定")
  map("n", "<leader>ci", session("line"), "現在行を下書きに添付")
  map("x", "<leader>ci", session("selection"), "選択範囲を下書きに添付")
  map("x", "ga", session("selection"), "選択範囲を下書きに添付")
  map("n", "<leader>cf", "<cmd>AgentChatAttachFile<CR>", "現在のファイル全体を下書きに添付")
  map("n", "<leader>cR", "<cmd>AgentChatReviewDiff<CR>", "差分レビュー (AiReview)")
  map({ "n", "x" }, "<leader>cm", function() require("agent_chat.ui.review_comments").comment() end, "レビューコメント")
end

function M.buffer(scope, buf, actions)
  local function map(mode, key, action, nowait)
    vim.keymap.set(mode, key, action, { buffer = buf, silent = true, nowait = nowait })
  end

  if scope == "input" or scope == "transcript" then
    map("n", "<Esc>", actions.close, true)
    map("n", "<Tab>", actions.switch_pane, true)
    map("n", "q", actions.stop, true)
    map({ "n", "i" }, "<C-c>", actions.stop, true)
    -- Chat text isn't a tag target. Keep mouse positioning without tag lookup.
    map({ "n", "i", "x" }, "<C-LeftMouse>", "<LeftMouse>", true)
    if actions.switch_backend then
      map("n", "ga", actions.switch_backend, true)
      map("n", "gl", actions.show_tools, true)
      map("n", "gO", actions.open_actions, true)
    end
    if scope == "input" then
      -- Keep Insert-mode Enter available for Blink completion and newlines.
      map("n", "<CR>", actions.send, true)
    else
      for _, key in ipairs({ "i", "I", "a", "A", "o", "O" }) do
        map("n", key, function()
          if actions.focus_input() then vim.cmd.startinsert() end
        end, true)
      end
      map("n", "gx", actions.open_link, true)
      map("n", "<CR>", actions.activate_row, true)
    end
  elseif scope == "tools" then
    map("n", "<CR>", actions.toggle_fold)
    map("n", "q", actions.close, true)
    map("n", "<Esc>", actions.close, true)
  elseif scope == "workspace_sessions" then
    map("n", "q", actions.close, true)
    map("n", "<Esc>", actions.close, true)
    map("n", "<CR>", actions.open_session, true)
    if actions.next_session then
      map("n", "j", actions.next_session, true)
      map("n", "gj", actions.next_session, true)
    end
    if actions.previous_session then
      map("n", "k", actions.previous_session, true)
      map("n", "gk", actions.previous_session, true)
    end
    if actions.refresh then map("n", "<C-l>", actions.refresh, true) end
    if actions.end_session then
      map("n", "d", actions.end_session, true)
      map("n", "D", actions.end_session, true)
    end
  elseif scope == "permission_diff" or scope == "session_context" then
    map("n", "q", actions.close)
    map("n", "<Esc>", actions.close, true)
  elseif scope == "review_comment" then
    map({ "n", "i" }, "<C-CR>", actions.save, true)
    map("n", "<CR>", actions.save, true)
    map("n", "<Esc>", actions.cancel, true)
    map("n", "q", actions.cancel, true)
  end
end

return M
