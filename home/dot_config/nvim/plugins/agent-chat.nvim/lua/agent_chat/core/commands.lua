local M = {}

function M.backend_name(name)
  return name:gsub("^[/\\]+", "")
end

-- The composer uses backslashes to distinguish ACP commands from UI actions.
-- Only translate an advertised command at the start; leave paths and prose alone.
function M.to_backend(text, commands)
  local name, rest = text:match("^[ \t]*\\([%w_:%-]+)(.*)$")
  if not name or (rest ~= "" and not rest:match("^%s")) then return text end
  for _, command in ipairs(commands or {}) do
    if M.backend_name(command.name) == name then return "/" .. name .. rest end
  end
  return text
end

return M
