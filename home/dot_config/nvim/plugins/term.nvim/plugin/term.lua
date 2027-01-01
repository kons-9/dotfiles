if vim.g.loaded_term_nvim then
  return
end
vim.g.loaded_term_nvim = 1

---@param raw string|nil
---@return integer|nil
local function parse_size(raw)
  if raw == nil or raw == "" then
    return nil
  end
  local num = tonumber(raw) or tonumber(raw:match("^size=(%d+)$"))
  if num and num > 0 then
    return math.floor(num)
  end
  return nil
end

vim.api.nvim_create_user_command("TermToggle", function(opts)
  local raw = opts.fargs[1]
  local size
  if raw ~= nil and raw ~= "" then
    size = parse_size(raw)
    if not size then
      vim.notify(("term: invalid size: %s"):format(raw), vim.log.levels.ERROR)
      return
    end
  end
  require("term").toggle({ size = size, layout = "split" })
end, {
  nargs = "?",
  desc = "Toggle bottom split terminal",
})

vim.api.nvim_create_user_command("TermToggleAll", function()
  require("term").toggle_all()
end, {
  nargs = 0,
  desc = "Close all open terminal windows or reopen the last active terminal",
})

vim.api.nvim_create_user_command("TermFloat", function(opts)
  local cmd = vim.trim(opts.args or "")
  if cmd == "" then
    cmd = nil
  end
  require("term").toggle({ layout = "float", cmd = cmd })
end, {
  nargs = "*",
  desc = "Toggle centered floating terminal (optionally running a command)",
})
