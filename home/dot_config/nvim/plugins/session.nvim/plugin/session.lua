if vim.g.loaded_session_nvim then
  return
end
vim.g.loaded_session_nvim = 1

local function complete_sessions(arglead)
  local sessions = require("session").list()
  if not arglead or arglead == "" then
    return sessions
  end
  local matched = {}
  for _, name in ipairs(sessions) do
    if name:sub(1, #arglead) == arglead then
      matched[#matched + 1] = name
    end
  end
  return matched
end

vim.api.nvim_create_user_command("SessionSave", function(opts)
  local name = opts.args ~= "" and opts.args or nil
  require("session").save(name)
end, {
  nargs = "*",
  complete = complete_sessions,
  desc = "Save current Neovim session",
})

vim.api.nvim_create_user_command("SessionRestore", function(opts)
  local name = opts.args ~= "" and opts.args or nil
  require("session").restore(name)
end, {
  nargs = "*",
  complete = complete_sessions,
  desc = "Restore a saved Neovim session",
})
