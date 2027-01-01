local dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "agent-chat.nvim")

local function excerpt(value, limit)
  if type(value) ~= "string" then return end
  local text = vim.trim(value:gsub("%c", " "))
  if text == "" then return end
  local prefix = vim.fn.strcharpart(text, 0, limit)
  return prefix == text and text or prefix .. "…"
end

local backend_names = { pi = "Pi", opencode = "OpenCode" }

return {
  {
    dir = dir,
    name = "agent-chat.nvim",
    event = "VeryLazy",
    cond = function()
      return vim.fn.isdirectory(dir) == 1
    end,
    config = function()
      require("agent_chat.ui.keymap_hooks").setup(require("keymapping.agent_chat").buffer)
      local group = vim.api.nvim_create_augroup("AgentChatNotify", { clear = true })
      vim.api.nvim_create_autocmd("User", {
        group = group,
        pattern = "AgentChatResponseCompleted",
        callback = function(ev)
          local data = ev.data or {}
          local parts = { "AgentChat" }
          parts[#parts + 1] = backend_names[data.backend]
          local project = type(data.cwd) == "string" and vim.fs.basename(data.cwd) or nil
          parts[#parts + 1] = excerpt(data.title, 40) or excerpt(project, 40)
          local prompt = excerpt(data.prompt, 60)
          local message = prompt and ("応答が完了しました: 「%s」"):format(prompt) or "応答が完了しました"
          require("wezterm_notify").show(message, table.concat(parts, " / "))
        end,
      })
    end,
  },
}
