local M = {}
local api = vim.api
local keymaps = require("agent_chat.ui.keymap_hooks")
local layout = require("agent_chat.ui.layout")
local ns = api.nvim_create_namespace("agent_chat.review_comments")

function M.render(buf, items)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local line_count = api.nvim_buf_line_count(buf)
  for _, item in ipairs(items) do
    if item.first <= line_count then
      local lines = {}
      for _, line in ipairs(vim.split(item.text, "\n", { plain = true })) do
        lines[#lines + 1] = { { "💬 " .. line, "DiagnosticHint" } }
      end
      api.nvim_buf_set_extmark(buf, ns, item.first - 1, 0, {
        virt_lines = lines,
        virt_lines_above = true,
      })
    end
  end
end

function M.open(location, on_save)
  local origin = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local width = math.max(1, math.min(80, vim.o.columns - 4))
  local height = math.max(1, math.min(12, math.floor(vim.o.lines / 3)))
  local win = api.nvim_open_win(buf, true, {
    relative = "editor", style = "minimal", border = "rounded",
    width = width, height = height,
    row = math.max(0, math.floor((vim.o.lines - height - 2) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
    title = " Review comment: " .. location .. " ",
    footer = " :ReviewCommentSave / :ReviewCommentCancel ",
  })

  local function close()
    local focused = api.nvim_get_current_win() == win
    if focused then vim.cmd.stopinsert() end
    api.nvim_win_close(win, true)
    if focused and api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
  end

  local function save()
    if not layout.owns(win, buf) then return end
    local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    close()
    on_save(text)
  end

  local function cancel()
    if layout.owns(win, buf) then close() end
  end

  api.nvim_buf_create_user_command(buf, "ReviewCommentSave", save, { desc = "Save this review comment" })
  api.nvim_buf_create_user_command(buf, "ReviewCommentCancel", cancel, { desc = "Discard this review comment" })
  keymaps.apply("review_comment", buf, { save = save, cancel = cancel })
  if api.nvim_get_current_win() == win then vim.cmd.startinsert() end
end

return M
