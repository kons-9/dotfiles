vim.api.nvim_create_user_command("ChatPreview", function()
  require("agent_chat").open()
end, { desc = "Open the standalone mock chat UI (no backend)" })

local function agent_command(name, new)
  vim.api.nvim_create_user_command(name, function(opts)
    require("agent_chat.ui.sessions").open(opts.args, new)
  end, {
    nargs = "?",
    complete = function(prefix)
      return vim.tbl_filter(function(backend) return vim.startswith(backend, prefix) end, { "pi", "opencode" })
    end,
    desc = new and "Start another agent session" or "Open or reconnect to an agent session",
  })
end

agent_command("AgentChat", false)
agent_command("AgentChatNew", true)
vim.api.nvim_create_user_command("AgentChatSessions", function()
  require("agent_chat.ui.sessions").sessions()
end, { desc = "Choose an agent session to reconnect to" })
vim.api.nvim_create_user_command("AgentChatActiveSessions", function()
  require("agent_chat.ui.sessions").active_sessions()
end, { desc = "Show live agent sessions for this workspace in a right split" })
vim.api.nvim_create_user_command("AgentChatImport", function(opts)
  require("agent_chat.ui.sessions").import_pi(opts.args)
end, { nargs = "?", desc = "Open a copy of a saved Pi session without modifying the original" })
vim.api.nvim_create_user_command("AgentChatReview", function()
  require("agent_chat.ui.sessions").review()
end, { desc = "Attach local AgentChat review comments to the draft" })
vim.api.nvim_create_user_command("AgentChatReviewDiff", function()
  require("agent_chat.ui.actions").review_diff()
end, { desc = "Open the AiReview changes picker" })
vim.api.nvim_create_user_command("AgentChatReviewComment", function()
  require("agent_chat.ui.review_comments").comment()
end, { desc = "Add or edit a local AgentChat review comment" })
vim.api.nvim_create_user_command("AgentChatReviewComments", function()
  require("agent_chat.ui.sessions").review_comments()
end, { desc = "Manage local AgentChat review comments" })
require("agent_chat.ui.review_comments").setup()
vim.api.nvim_create_user_command("AgentChatTools", function()
  require("agent_chat").show_tools()
end, { desc = "Open the live tool and SubAgent history" })
vim.api.nvim_create_user_command("AgentChatContext", function()
  require("agent_chat").show_context()
end, { desc = "Show the current session's reported context metadata" })
vim.api.nvim_create_user_command("AgentChatRename", function()
  require("agent_chat").rename()
end, { desc = "Change the current AgentChat session display title" })
vim.api.nvim_create_user_command("AgentChatChronicle", function()
  require("agent_chat").prepare_chronicle()
end, { desc = "Prepare a Chronicle prompt for the current conversation" })
vim.api.nvim_create_user_command("AgentChatAttachFile", function()
  require("agent_chat.ui.sessions").file()
end, { desc = "Attach the current file buffer to the AgentChat draft" })
vim.api.nvim_create_user_command("AgentChatActions", function()
  require("agent_chat.ui.actions").open()
end, { desc = "Open AgentChat's action picker" })
vim.api.nvim_create_user_command("AgentChatCheck", function()
  require("agent_chat.integrations.broker_client").check(function(err, paths)
    if err then return vim.notify(err, vim.log.levels.ERROR, { title = "AgentChatCheck" }) end
    local errors = paths.errors or {}
    local function show(key)
      return paths[key] or errors[key] or "見つかりません"
    end
    vim.notify(table.concat({
      "Node.js " .. (paths.nodeVersion or "") .. ": " .. show("node"),
      "mise: " .. (paths.mise or "未検出（任意）"),
      "pi-acp: " .. show("piAcp"),
      "pi: " .. show("pi"),
      "opencode (任意): " .. show("opencode"),
      "現在の Neovim の環境で確認しました。セッションは開始していません。",
    }, "\n"), (errors.piAcp or errors.pi) and vim.log.levels.WARN or vim.log.levels.INFO, { title = "AgentChatCheck" })
  end)
end, { desc = "Check AgentChat executable paths without starting a session" })
vim.api.nvim_create_user_command("AgentChatRestart", function()
  require("agent_chat.ui.sessions").restart()
end, { desc = "Restart the local broker and restore active Pi sessions" })
vim.api.nvim_create_user_command("AgentChatShutdown", function()
  if vim.fn.confirm("AgentChat の全セッションを終了しますか？（送信待ちのメッセージも破棄します）", "&No\n&Yes", 1) ~= 2 then return end
  require("agent_chat.integrations.broker_client").request("shutdown", {}, function(err)
    if err then vim.notify(err, vim.log.levels.ERROR, { title = "AgentChat" }) end
  end)
end, { desc = "Stop the local broker and its agent sessions" })
