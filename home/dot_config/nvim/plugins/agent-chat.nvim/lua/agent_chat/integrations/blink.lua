local Source = {}
Source.__index = Source
local commands = require("agent_chat.core.commands")
local chronicle = require("agent_chat.core.chronicle")

-- Fixtures only. Once there is a backend, use the active session's inventory.
local demo_commands = {
  { name = "/skill:code-review", description = "変更内容をレビューする" },
  { name = "/skill:explain", description = "選択したコードを説明する" },
  { name = "/help", description = "利用できるコマンドを表示する" },
}

function Source.new()
  return setmetatable({}, Source)
end

function Source:get_trigger_characters()
  return { "/", "\\", ":" }
end

function Source:get_completions(ctx, callback)
  local row, col = ctx.cursor[1] - 1, ctx.cursor[2]
  local start, prefix = ctx.line:sub(1, col):match("^[ \t]*()([/\\])[%w_:%-]*$")
  local items = {}
  if start then
    local suffix = ctx.line:sub(col + 1):match("^[%w_:%-]*")
    local live = ctx.bufnr and vim.b[ctx.bufnr].chat_preview_commands
    local inventory, category
    if prefix == "/" then
      inventory, category = live and { chronicle.completion } or {}, "[AgentChat] "
    else
      inventory, category = live or demo_commands, live and "[エージェント] " or "[プレビュー] "
    end
    for _, command in ipairs(inventory) do
      local name = prefix .. commands.backend_name(command.name)
      items[#items + 1] = {
        label = name,
        kind = vim.lsp.protocol.CompletionItemKind.Text,
        documentation = category .. (command.description or ""),
        textEdit = {
          newText = name,
          range = {
            start = { line = row, character = start - 1 },
            ["end"] = { line = row, character = col + #suffix },
          },
        },
      }
    end
  end
  -- All matching candidates are already available in the command token. Let Blink
  -- filter them while typing instead of replacing the list during auto-insert.
  callback({ items = items, is_incomplete_forward = not start, is_incomplete_backward = not start })
end

return Source
