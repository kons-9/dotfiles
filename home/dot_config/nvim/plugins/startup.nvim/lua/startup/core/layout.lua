local M = {}

local NAVIGATION_KEYS = {
  h = true,
  j = true,
  k = true,
  l = true,
}

local MRU_KEY_POOL = {
  "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
  "a", "b", "c", "d", "e", "f", "g", "h", "i", "j",
  "k", "l", "m", "n", "o", "p", "q", "r", "s", "t",
  "u", "v", "w", "x", "y", "z",
}

--- Default Startify-like banner lines.
---@return string[]
function M.default_header()
  return {
    "   _   _                 _",
    "  | \\ | | ___  _____   _(_)_ __ ___",
    "  |  \\| |/ _ \\/ _ \\ \\ / / | '_ ` _ \\",
    "  | |\\  |  __/ (_) \\ V /| | | | | | |",
    "  |_| \\_|\\___|\\___/ \\_/ |_|_| |_| |_|",
  }
end

local function normalize_mru_item(item)
  if type(item) == "string" then
    if item == "" then
      return nil, nil
    end
    return item, item
  end
  if type(item) == "table" and type(item.path) == "string" and item.path ~= "" then
    local display = (type(item.display) == "string" and item.display ~= "") and item.display or item.path
    return item.path, display
  end
  return nil, nil
end

local function next_mru_key(pool_index, reserved)
  while pool_index <= #MRU_KEY_POOL do
    local candidate = MRU_KEY_POOL[pool_index]
    pool_index = pool_index + 1
    if not reserved[candidate] and not NAVIGATION_KEYS[candidate] then
      return candidate, pool_index
    end
  end
  return nil, pool_index
end

--- Build a pure dashboard render model without any Neovim API dependency.
---@param input? { header?: string[], actions?: table[], mru_cwd?: (string|table)[], mru_all?: (string|table)[], cwd?: string }
---@return { lines: string[], keymaps: table<string, { action: any, label: string, line: integer }>, highlights: table[] }
function M.build(input)
  input = input or {}

  local header = input.header
  if header == nil then
    header = M.default_header()
  end

  local actions = input.actions
  if actions == nil then
    actions = {}
  end

  local mru_cwd = input.mru_cwd or {}
  local mru_all = input.mru_all or {}

  local lines = {}
  local keymaps = {}
  local highlights = {}
  local reserved = {}

  local function push_line(text)
    lines[#lines + 1] = text
    return #lines
  end

  local function push_section_break()
    if #lines == 0 then
      push_line("")
    elseif lines[#lines] ~= "" then
      push_line("")
    end
  end

  local function push_section_title(title)
    push_section_break()
    local text = "  " .. title
    local row = push_line(text)
    highlights[#highlights + 1] = {
      line = row - 1,
      col_start = 2,
      col_end = #text,
      hl_group = "StartupSection",
    }
  end

  local function push_item(key, label, action, label_hl)
    local key_token = "[" .. key .. "]"
    local text = "  " .. key_token .. " " .. label
    local row = push_line(text)

    highlights[#highlights + 1] = {
      line = row - 1,
      col_start = 2,
      col_end = 2 + #key_token,
      hl_group = "StartupKey",
    }
    highlights[#highlights + 1] = {
      line = row - 1,
      col_start = 2 + #key_token + 1,
      col_end = #text,
      hl_group = label_hl,
    }

    keymaps[key] = {
      action = action,
      label = label,
      line = row,
    }
    reserved[key] = true
  end

  -- 1. Header section
  if #header > 0 then
    push_line("")
    for i = 1, #header do
      local text = header[i]
      if type(text) == "string" then
        local row = push_line(text)
        if #text > 0 then
          highlights[#highlights + 1] = {
            line = row - 1,
            col_start = 0,
            col_end = #text,
            hl_group = "StartupHeader",
          }
        end
      end
    end
  end

  -- 2. Actions section
  local valid_actions = {}
  for i = 1, #actions do
    local item = actions[i]
    if type(item) == "table" and type(item.key) == "string" and item.key ~= "" then
      local action = item.action ~= nil and item.action or item.cmd
      if action ~= nil then
        valid_actions[#valid_actions + 1] = {
          key = item.key,
          label = type(item.label) == "string" and item.label or item.key,
          action = action,
        }
      end
    end
  end

  if #valid_actions > 0 then
    push_section_title("Actions")
    for i = 1, #valid_actions do
      local item = valid_actions[i]
      push_item(item.key, item.label, item.action, "StartupLabel")
    end
  end

  -- 3. MRU (cwd) section
  local pool_index = 1
  local valid_cwd = {}
  for i = 1, #mru_cwd do
    local path, display = normalize_mru_item(mru_cwd[i])
    if path then
      valid_cwd[#valid_cwd + 1] = { path = path, display = display }
    end
  end

  if #valid_cwd > 0 then
    local title = (type(input.cwd) == "string" and input.cwd ~= "") and ("MRU (" .. input.cwd .. ")") or "MRU (cwd)"
    push_section_title(title)
    for i = 1, #valid_cwd do
      local key
      key, pool_index = next_mru_key(pool_index, reserved)
      if not key then
        break
      end
      local item = valid_cwd[i]
      push_item(key, item.display, { type = "open_file", path = item.path }, "StartupPath")
    end
  end

  -- 4. MRU (all) section
  local valid_all = {}
  for i = 1, #mru_all do
    local path, display = normalize_mru_item(mru_all[i])
    if path then
      valid_all[#valid_all + 1] = { path = path, display = display }
    end
  end

  if #valid_all > 0 then
    push_section_title("MRU")
    for i = 1, #valid_all do
      local key
      key, pool_index = next_mru_key(pool_index, reserved)
      if not key then
        break
      end
      local item = valid_all[i]
      push_item(key, item.display, { type = "open_file", path = item.path }, "StartupPath")
    end
  end

  return {
    lines = lines,
    keymaps = keymaps,
    highlights = highlights,
  }
end

return M
