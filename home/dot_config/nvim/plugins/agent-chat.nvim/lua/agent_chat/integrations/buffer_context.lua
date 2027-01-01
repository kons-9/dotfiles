local M = {}
local api = vim.api

local function code_block(text, filetype)
  local width = 3
  for run in text:gmatch("`+") do
    width = math.max(width, #run + 1)
  end
  local fence = ("`"):rep(width)
  local language = filetype:match("^[%w_.+-]*$") or ""
  return fence .. language .. "\n" .. text .. "\n" .. fence
end

---Capture the current buffer's live Visual selection before leaving Visual mode.
---@param buf? integer
---@return { label: string, text: string }?, string?
function M.selection(buf)
  local current = api.nvim_get_current_buf()
  if buf and buf ~= 0 and buf ~= current then
    return nil, "The Visual selection belongs to the current buffer."
  end
  local mode = vim.fn.mode()
  if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
    return nil, "Select text in Visual mode before capturing it."
  end
  if vim.fn.exists("*getregion") == 0 then
    return nil, "Capturing a Visual selection requires Neovim's getregion()."
  end

  local anchor, cursor = vim.fn.getpos("v"), vim.fn.getpos(".")
  local first, last = math.min(anchor[2], cursor[2]), math.max(anchor[2], cursor[2])
  local region_type = mode
  if mode == "\22" and vim.fn.getcurpos()[5] == vim.v.maxcol then
    -- Blockwise $ extends through every selected line's end, not just the cursor line's end.
    local left = math.min(vim.fn.virtcol("v", true)[1], vim.fn.virtcol(".", true)[1])
    local right = left
    for row = first, last do
      right = math.max(right, vim.fn.virtcol({ row, #vim.fn.getline(row) + 1 }))
    end
    region_type = mode .. (right - left + 1)
  end
  local lines = vim.fn.getregion(anchor, cursor, { type = region_type })
  if #lines == 0 then
    return nil, "The Visual selection is empty."
  end
  local name = api.nvim_buf_get_name(current)
  name = name == "" and "[No Name]" or vim.fn.fnamemodify(name, ":~:.")
  local range = first == last and tostring(first) or ("%d-%d"):format(first, last)
  return {
    label = ("Selection: %s:%s"):format(name, range),
    text = code_block(table.concat(lines, "\n"), vim.bo[current].filetype),
  }
end

function M.can_share_code()
  return vim.g.agent_chat_send_code ~= false
end

function M.current_line()
  local buf = api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" then return nil, "通常のファイルバッファで使ってください" end
  local text = api.nvim_get_current_line()
  if vim.trim(text) == "" then return nil, "カーソル行に添付する内容がありません" end
  local name = api.nvim_buf_get_name(buf)
  name = name == "" and "[No Name]" or vim.fn.fnamemodify(name, ":~:.")
  return {
    label = ("Line: %s:%d"):format(name, api.nvim_win_get_cursor(0)[1]),
    text = code_block(text, vim.bo[buf].filetype),
  }
end

local windows = vim.fn.has("win32") == 1

local function canonical(path)
  local function resolve(candidate)
    local real = vim.uv.fs_realpath(candidate)
    if real then return real end
    local parent = vim.fs.dirname(candidate)
    if not parent or parent == candidate then return candidate end
    return vim.fs.joinpath(resolve(parent), vim.fs.basename(candidate))
  end
  return vim.fs.normalize(resolve(path), { expand_env = false })
end

function M.canonical_root(cwd)
  return canonical(cwd):gsub("/+$", "")
end

-- Path inclusion uses the session root and resolves existing symlinks before
-- offering a buffer. No files are read from disk for these attachments.
function M.buffer_path(buf, cwd, canonical_root)
  if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" then return end
  local name = api.nvim_buf_get_name(buf)
  if name == "" then return end
  local path = canonical(name)
  local root = canonical_root or M.canonical_root(cwd)
  local prefix = root .. "/"
  if (windows and path:lower() or path):sub(1, #prefix) == (windows and prefix:lower() or prefix) then
    return path:sub(#prefix + 1)
  end
end

function M.buffer_attachment(buf, cwd, diagnostics)
  local path = M.buffer_path(buf, cwd)
  if not path then return nil, "現在の AgentChat の範囲外にあるバッファです" end
  if not M.can_share_code() then return nil, "コード共有の設定が無効です" end
  if diagnostics then
    local items = vim.diagnostic.get(buf)
    if #items == 0 then return nil, "選んだファイルに診断情報はありません" end
    table.sort(items, function(a, b)
      if a.lnum == b.lnum then return a.col < b.col end
      return a.lnum < b.lnum
    end)
    local lines = {}
    for i = 1, math.min(#items, 80) do
      local item = items[i]
      lines[i] = ("%d:%d [%s] %s"):format(item.lnum + 1, item.col + 1,
        vim.diagnostic.severity[item.severity] or "?", item.message:gsub("%c", " "))
    end
    if #items > #lines then lines[#lines + 1] = "… ほか " .. (#items - #lines) .. " 件" end
    return { label = "Diagnostics: " .. path, text = code_block(table.concat(lines, "\n"), "text") }
  end
  if api.nvim_buf_get_offset(buf, api.nvim_buf_line_count(buf)) > 65536 then
    return nil, "64 KiB を超えるファイルは必要な範囲を Visual 選択して添付してください"
  end
  local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  return { label = "File: " .. path, text = code_block(text, vim.bo[buf].filetype) }
end

return M
