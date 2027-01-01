local core_pr = require("pr_review.core.pr")

local M = {}

local STATUS_HL = {
  A = "DiffAdd",
  M = "DiffChange",
  D = "DiffDelete",
  R = "DiffChange",
  C = "DiffAdd",
  T = "DiffChange",
}

---@return table|nil
function M.get_picker()
  if type(_G.Snacks) == "table" and _G.Snacks.picker then
    return _G.Snacks.picker
  end
  local ok, snacks = pcall(require, "snacks")
  if ok and type(snacks) == "table" and snacks.picker then
    return snacks.picker
  end
  return nil
end

---@param snacks_picker table
---@param picker_opts table
local function open_picker(snacks_picker, picker_opts)
  if type(snacks_picker.pick) == "function" then
    return snacks_picker.pick(picker_opts)
  end
  return snacks_picker(picker_opts)
end

---@param ctx table
local function preview_file_item(ctx)
  local item = ctx and ctx.item
  if not item then
    return
  end
  if item.file then
    if type(_G.Snacks) == "table" and type(_G.Snacks.picker) == "table" and type(_G.Snacks.picker.preview) == "table" and type(_G.Snacks.picker.preview.file) == "function" then
      return _G.Snacks.picker.preview.file(ctx)
    end
    local ok, snacks_preview = pcall(require, "snacks.picker.preview")
    if ok and type(snacks_preview) == "table" and type(snacks_preview.file) == "function" then
      return snacks_preview.file(ctx)
    end
    if ctx.preview and type(ctx.preview.file) == "function" then
      return ctx.preview:file()
    end
  end
  local preview_data = type(item.preview) == "table" and item.preview or nil
  local text = preview_data and preview_data.text or ""
  local ft = preview_data and preview_data.ft or "text"
  local lines = vim.split(text, "\n", { plain = true })
  if ctx.preview and type(ctx.preview.set_lines) == "function" then
    if type(ctx.preview.reset) == "function" then
      ctx.preview:reset()
    end
    ctx.preview:set_lines(lines)
    if type(ctx.preview.highlight) == "function" then
      ctx.preview:highlight({ ft = ft })
    end
  elseif ctx.buf and vim.api.nvim_buf_is_valid(ctx.buf) then
    vim.bo[ctx.buf].modifiable = true
    vim.api.nvim_buf_set_lines(ctx.buf, 0, -1, false, lines)
    vim.bo[ctx.buf].filetype = ft
    vim.bo[ctx.buf].modifiable = false
  end
end

---@param files table[]
---@param opts? { title?: string, format_item?: fun(entry: table): string }
---@param on_select? fun(entry: table)
---@return boolean handled
function M.pick_files(files, opts, on_select)
  local snacks_picker = M.get_picker()
  if not snacks_picker then
    return false
  end

  opts = opts or {}
  local title = opts.title or "PR Changed Files"
  local format_item = opts.format_item

  local items = {}
  for idx, entry in ipairs(files) do
    local text = format_item and format_item(entry) or (entry.path or "")
    local item = {
      idx = idx,
      text = text,
      entry = entry,
    }
    if entry.status ~= "D" and entry.abs_path and vim.uv.fs_stat(entry.abs_path) then
      item.file = entry.abs_path
    else
      item.preview = {
        text = string.format("Deleted file: %s\n(Select to view base file in diff)", entry.path or ""),
        ft = "text",
      }
    end
    table.insert(items, item)
  end

  open_picker(snacks_picker, {
    title = title,
    items = items,
    preview = preview_file_item,
    format = function(item)
      local entry = item.entry
      local status = entry.status or "M"
      local hl = STATUS_HL[status] or "Normal"
      local display_path = entry.path or ""
      if entry.old_path and entry.old_path ~= "" and entry.old_path ~= display_path then
        display_path = string.format("%s -> %s", entry.old_path, display_path)
      end

      local ret = {
        { "[" .. status .. "] ", hl },
        { display_path .. " ", "Normal" },
      }
      if entry.binary then
        table.insert(ret, { "[binary]", "Comment" })
      else
        table.insert(ret, { "+" .. tostring(entry.added or 0) .. " ", "DiffAdd" })
        table.insert(ret, { "-" .. tostring(entry.removed or 0), "DiffDelete" })
      end
      return ret
    end,
    confirm = function(picker, item)
      picker:close()
      if item and item.entry and on_select then
        local entry = item.entry
        vim.schedule(function()
          on_select(entry)
        end)
      end
    end,
  })

  return true
end

---@param prs table[]
---@param opts? { title?: string, format_item?: fun(pr: table): string }
---@param on_select? fun(pr: table)
---@return boolean handled
function M.pick_prs(prs, opts, on_select)
  local snacks_picker = M.get_picker()
  if not snacks_picker then
    return false
  end

  opts = opts or {}
  local title = opts.title or "Open Pull Requests"
  local format_item = opts.format_item

  local items = {}
  for idx, pr in ipairs(prs) do
    local author_login = core_pr.author_login(pr.author)
    local preview_lines = {
      string.format("# #%s %s", tostring(pr.number or "?"), pr.title or ""),
      "",
      string.format("- **Repository**: %s", pr.repo_name or pr.repo_root or ""),
      string.format("- **Author**: %s", author_login ~= "" and ("@" .. author_login) or "unknown"),
      string.format("- **Branch**: `%s` -> `%s`", pr.headRefName or "?", pr.baseRefName or "?"),
      string.format("- **URL**: %s", pr.url or ""),
    }
    table.insert(items, {
      idx = idx,
      text = format_item and format_item(pr) or tostring(pr.title or pr.number or ""),
      pr = pr,
      preview = {
        text = table.concat(preview_lines, "\n"),
        ft = "markdown",
      },
    })
  end

  open_picker(snacks_picker, {
    title = title,
    items = items,
    preview = "preview",
    format = function(item)
      local pr = item.pr
      local ret = {}
      if pr.repo_name then
        table.insert(ret, { "[" .. pr.repo_name .. "] ", "Directory" })
      end
      table.insert(ret, { "#" .. tostring(pr.number or "?") .. " ", "Number" })
      table.insert(ret, { (pr.title or "") .. " ", "Normal" })
      local author_login = core_pr.author_login(pr.author)
      if author_login ~= "" then
        table.insert(ret, { "@" .. author_login .. " ", "Comment" })
      end
      if pr.headRefName and pr.baseRefName then
        table.insert(ret, { string.format("(%s -> %s)", pr.headRefName, pr.baseRefName), "Comment" })
      end
      return ret
    end,
    confirm = function(picker, item)
      picker:close()
      if item and item.pr and on_select then
        local pr = item.pr
        vim.schedule(function()
          on_select(pr)
        end)
      end
    end,
  })

  return true
end

return M
