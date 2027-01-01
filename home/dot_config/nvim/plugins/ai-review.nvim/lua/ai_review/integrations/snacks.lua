-- snacks.nvim (`Snacks.picker`) specific adapter only.
-- Owns Snacks layout, preview rendering, deferred vim.schedule confirm, and keybindings.

local M = {}

---@param status string
---@return string
local function status_hl(status)
  if status == "A" then
    return "DiffAdd"
  elseif status == "D" then
    return "DiffDelete"
  end
  return "DiffChange"
end

--- Resolve `Snacks.picker` callable if snacks.nvim is loaded.
---@return fun(opts: table)?
function M.get_pick()
  local snacks = _G.Snacks
  if type(snacks) ~= "table" or not snacks.picker then
    return nil
  end
  if type(snacks.picker) == "table" and type(snacks.picker.pick) == "function" then
    return snacks.picker.pick
  end
  if type(snacks.picker) == "function" then
    return snacks.picker
  end
  local mt = getmetatable(snacks.picker)
  if mt and type(mt.__call) == "function" then
    return function(opts)
      return snacks.picker(opts)
    end
  end
  return nil
end

--- Return true when Snacks.picker is available.
---@return boolean
function M.is_available()
  return M.get_pick() ~= nil
end

--- Render unified diff preview inside a Snacks.picker preview context.
---@param ctx table
---@param get_preview_lines fun(change: table): string[]
local function render_diff_preview(ctx, get_preview_lines)
  if not ctx or not ctx.item or not ctx.item.change then
    return
  end
  local change = ctx.item.change
  local lines = get_preview_lines(change)
  local title = string.format("[%s] %s (%s)", change.repo_name, change.path, change.status)

  if ctx.preview and type(ctx.preview.set_lines) == "function" then
    if type(ctx.preview.reset) == "function" then
      ctx.preview:reset()
    end
    if type(ctx.preview.set_title) == "function" then
      ctx.preview:set_title(title)
    end
    ctx.preview:set_lines(lines)
    if type(ctx.preview.highlight) == "function" then
      ctx.preview:highlight({ ft = "diff" })
    end
  elseif ctx.buf and vim.api.nvim_buf_is_valid(ctx.buf) then
    vim.bo[ctx.buf].modifiable = true
    vim.api.nvim_buf_set_lines(ctx.buf, 0, -1, false, lines)
    vim.bo[ctx.buf].filetype = "diff"
    vim.bo[ctx.buf].modifiable = false
  end
end

--- Open the changes picker via Snacks.picker.
---@param spec { title: string, get_items: fun(): table[], get_preview_lines: fun(change: table): string[], on_confirm: fun(change: table), on_undo: fun(change: table): boolean, on_toggle_reviewed: fun(change: table), picker_keys?: table }
---@return boolean opened
function M.open_changes(spec)
  local snacks_pick = M.get_pick()
  if not snacks_pick then
    return false
  end

  local picker_keys = type(spec.picker_keys) == "table" and spec.picker_keys or {}
  local input_keys = type(picker_keys.input) == "table" and picker_keys.input or {}
  local list_keys = type(picker_keys.list) == "table" and picker_keys.list or {}

  snacks_pick({
    source = "ai_review",
    title = spec.title,
    finder = function()
      return spec.get_items()
    end,
    format = function(item)
      local c = item.change
      return {
        { c.reviewed and "[x] " or "[ ] ", c.reviewed and "DiagnosticOk" or "Comment" },
        { c.status .. " ", status_hl(c.status) },
        { string.format("+%d ", c.added), "DiffAdd" },
        { string.format("-%d ", c.removed), "DiffDelete" },
        { string.format("[%s] ", c.repo_name), "Directory" },
        { c.path, "Normal" },
      }
    end,
    preview = function(ctx)
      render_diff_preview(ctx, spec.get_preview_lines)
    end,
    confirm = function(picker, item)
      if picker and type(picker.close) == "function" then
        picker:close()
      end
      if item and item.change then
        local change = item.change
        vim.schedule(function()
          spec.on_confirm(change)
        end)
      end
    end,
    actions = {
      undo_file = function(picker, item)
        if not item or not item.change then
          return
        end
        if spec.on_undo(item.change) then
          if picker and type(picker.find) == "function" then
            picker:find()
          end
        end
      end,
      toggle_reviewed = function(picker, item)
        if not item or not item.change then
          return
        end
        spec.on_toggle_reviewed(item.change)
        if picker and type(picker.find) == "function" then
          picker:find()
        end
      end,
    },
    win = {
      input = {
        keys = input_keys,
      },
      list = {
        keys = list_keys,
      },
    },
  })

  return true
end

--- Open the snapshot base picker via Snacks.picker.
---@param spec { title: string, entries: table[], format_entry: fun(entry: table): string, on_confirm: fun(entry: table) }
---@return boolean opened
function M.open_snapshots(spec)
  local snacks_pick = M.get_pick()
  if not snacks_pick then
    return false
  end

  local items = {}
  for _, e in ipairs(spec.entries) do
    items[#items + 1] = {
      text = spec.format_entry(e),
      entry = e,
    }
  end

  snacks_pick({
    source = "ai_review_snapshots",
    title = spec.title,
    items = items,
    layout = { preview = false },
    preview = "none",
    format = function(item)
      local e = item.entry
      return {
        { e.is_current and "* " or "  ", e.is_current and "DiagnosticOk" or "Comment" },
        { e.id .. "  ", "Title" },
        { e.label, "Normal" },
        {
          e.id == "HEAD" and "" or string.format("  (%d repos)", e.repo_count),
          "Comment",
        },
      }
    end,
    confirm = function(picker, item)
      if picker and type(picker.close) == "function" then
        picker:close()
      end
      if item and item.entry then
        local entry = item.entry
        vim.schedule(function()
          spec.on_confirm(entry)
        end)
      end
    end,
  })

  return true
end

return M
