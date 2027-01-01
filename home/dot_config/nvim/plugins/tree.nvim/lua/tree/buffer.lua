-- Editable scratch tree buffer, keymaps, conceal, live TextChanged reformatting,
-- and BufWriteCmd diff/confirm/execute workflow for tree.nvim.

local Registry = require("tree.core.registry")
local planner = require("tree.core.planner")
local renderer = require("tree.renderer")
local fs = require("tree.integrations.fs")
local ws_integration = require("tree.integrations.workspace")

local M = {}

local DECORATION_NS = vim.api.nvim_create_namespace("tree_nvim_decorations")
local ICON_OPTS = { default = true }
local devicons_cache = nil -- false when unavailable, table when loaded

local function get_devicons()
  if devicons_cache == nil then
    local ok, mod = pcall(require, "nvim-web-devicons")
    devicons_cache = (ok and type(mod) == "table") and mod or false
  end
  return devicons_cache or nil
end
local HIGHLIGHT_LINKS = {
  TreeRoot = "Title",
  TreeDirectory = "Directory",
  TreeGuide = "NonText",
  TreeToggle = "Special",
}

local function define_highlights()
  for group, link in pairs(HIGHLIGHT_LINKS) do
    vim.api.nvim_set_hl(0, group, { default = true, link = link })
  end
end

define_highlights()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("tree_nvim_highlights", { clear = true }),
  callback = define_highlights,
})

---@type table<integer, table>
local states = {}

-- Persist expanded directory state across open/close cycles within the Neovim session.
---@type table<string, boolean>
local saved_expanded_set = {}

---If `target_path` lives inside one of `roots`, expand all ancestor directories
---from the matching root down to `target_path`'s parent and return `target_path`.
---@param roots { name: string, path: string }[]
---@param expanded_set table<string, boolean>
---@param target_path string|nil
---@return string|nil
local function reveal_in_roots(roots, expanded_set, target_path)
  if type(target_path) ~= "string" or target_path == "" then
    return nil
  end
  local norm = fs.normalize_path(target_path)
  if not norm or norm == "" or not fs.exists(norm) then
    return nil
  end
  local target_key = fs.path_key(norm)

  for _, root in ipairs(roots) do
    local root_norm = fs.normalize_path(root.path)
    local root_key = fs.path_key(root_norm)
    if target_key == root_key then
      return norm
    end
    local prefix = root_key:sub(-1) == "/" and root_key or (root_key .. "/")
    if target_key:sub(1, #prefix) == prefix then
      expanded_set[root_key] = true
      local cur = fs.dirname(norm)
      while cur and cur ~= "" do
        local ckey = fs.path_key(cur)
        expanded_set[ckey] = true
        if ckey == root_key then
          break
        end
        local parent = fs.dirname(cur)
        if not parent or parent == cur then
          break
        end
        cur = parent
      end
      return norm
    end
  end

  return nil
end

---@param buf integer
---@param line_meta table
local function apply_decorations(buf, line_meta)
  vim.api.nvim_buf_clear_namespace(buf, DECORATION_NS, 0, -1)
  local devicons = get_devicons()

  local function highlight(row, first, last, group)
    if first < last then
      vim.api.nvim_buf_set_extmark(buf, DECORATION_NS, row, first, { end_col = last, hl_group = group })
    end
  end

  for i, meta in ipairs(line_meta.lines) do
    local row = i - 1
    local prefix_len = meta.id and (#meta.id + 2) or 0
    if prefix_len > 0 then
      vim.api.nvim_buf_set_extmark(buf, DECORATION_NS, row, 0, { end_col = prefix_len, conceal = "" })
    end

    local marker_col = meta.name_col - meta.marker_width
    highlight(row, prefix_len, marker_col, "TreeGuide")
    highlight(row, marker_col, meta.name_col, "TreeToggle")

    local name_hl = meta.is_root and "TreeRoot" or (meta.is_dir and "TreeDirectory" or nil)
    if name_hl then
      highlight(row, meta.name_col, #meta.raw, name_hl)
    end

    if devicons then
      local icon, icon_hl
      if meta.is_dir then
        icon = meta.is_expanded and "󰝰" or "󰉋"
        icon_hl = name_hl
      else
        -- Prefer the underlying file type for chezmoi templates like config.yaml.tmpl.
        icon, icon_hl = devicons.get_icon((meta.name:gsub("%.tmpl$", "")), nil, ICON_OPTS)
      end
      if icon then
        if meta.marker_width > 0 then
          -- The open/closed folder icon replaces the marker visually. The
          -- editable text still contains it for parsing and pasting.
          vim.api.nvim_buf_set_extmark(buf, DECORATION_NS, row, marker_col, {
            end_col = meta.name_col,
            conceal = "",
          })
        end
        vim.api.nvim_buf_set_extmark(buf, DECORATION_NS, row, meta.name_col, {
          virt_text = { { icon .. " ", icon_hl } },
          virt_text_pos = "inline",
        })
      end
    end
  end
end

---@param win integer
local function apply_window_options(win)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  vim.wo[win].conceallevel = 3
  vim.wo[win].concealcursor = "nvic"
  vim.wo[win].wrap = false
end

---@param roots { name: string, path: string }[]
---@param is_workspace boolean
---@return string
local function make_buf_name(roots, is_workspace)
  if is_workspace then
    return "tree://workspace"
  end
  local first = roots[1]
  return "tree://" .. (first and first.path or "")
end

---@param buf integer
---@param name string
local function set_unique_buf_name(buf, name)
  if vim.api.nvim_buf_get_name(buf) == name then
    return
  end
  for _, other in ipairs(vim.api.nvim_list_bufs()) do
    if other ~= buf and vim.api.nvim_buf_is_valid(other) and vim.api.nvim_buf_get_name(other) == name then
      local visible = #vim.fn.win_findbuf(other) > 0
      local modified = vim.bo[other].modified
      if not visible and not modified then
        pcall(vim.api.nvim_buf_delete, other, { force = true })
      else
        pcall(vim.api.nvim_buf_set_name, buf, name .. "#" .. tostring(buf))
        return
      end
    end
  end
  pcall(vim.api.nvim_buf_set_name, buf, name)
end

---@param state table
---@param focus_path? string
local function render_buffer(state, focus_path)
  local buf = state.buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local gen = (state.render_gen or 0) + 1
  state.render_gen = gen

  -- Pre-scan all expanded directories using pure libuv fs_scandir.
  local dir_entries = {}
  local candidate_paths = {}
  local multi_root = #state.roots > 1
  local function prescan(dir_path)
    local dkey = fs.path_key(dir_path)
    if dir_entries[dkey] then
      return
    end
    local entries = fs.list_dir(dir_path, {
      show_hidden = state.show_hidden,
      skip_git_ignore = true,
    })
    dir_entries[dkey] = entries
    for i = 1, #entries do
      local entry = entries[i]
      if not state.show_hidden then
        candidate_paths[#candidate_paths + 1] = entry.path
      end
      if entry.is_dir and state.expanded_set[fs.path_key(entry.path)] then
        prescan(entry.path)
      end
    end
  end

  for _, root in ipairs(state.roots) do
    local root_expanded = (not multi_root) or state.expanded_set[fs.path_key(root.path)]
    if root_expanded then
      prescan(root.path)
    end
  end

  local async_uncached = nil
  if not state.show_hidden and #candidate_paths > 0 then
    -- Reuse cached git ignore decisions for paths already checked in this
    -- session; only query git for newly discovered paths (or after refresh).
    local cache = state.git_ignore_cache or {}
    state.git_ignore_cache = cache
    local uncached = {}
    for i = 1, #candidate_paths do
      local p = candidate_paths[i]
      if cache[fs.path_key(p)] == nil then
        uncached[#uncached + 1] = p
      end
    end
    if #uncached > 0 then
      async_uncached = uncached
    end

    for dkey, entries in pairs(dir_entries) do
      local kept = {}
      for i = 1, #entries do
        if cache[fs.path_key(entries[i].path)] ~= true then
          kept[#kept + 1] = entries[i]
        end
      end
      dir_entries[dkey] = kept
    end
  end

  local registry = Registry.new({ is_windows = fs.is_windows() })
  local fs_list = function(dir)
    return dir_entries[fs.path_key(dir)] or {}
  end

  local result = renderer.render(state.roots, state.expanded_set, registry, fs_list)
  state.registry = registry
  state.visible_entries = result.visible_entries
  state.line_meta = result.line_meta

  set_unique_buf_name(buf, make_buf_name(state.roots, state.is_workspace))

  state.reformatting = true
  local ok, err = pcall(function()
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, result.lines)
    vim.bo[buf].modified = false
  end)
  state.reformatting = false
  if not ok then
    vim.notify("tree.nvim: failed to render buffer: " .. tostring(err), vim.log.levels.ERROR)
    return
  end

  apply_decorations(buf, result.line_meta)

  -- Restore cursor on focus_path if requested.
  local win = vim.fn.bufwinid(buf)
  if win ~= -1 and vim.api.nvim_win_is_valid(win) then
    apply_window_options(win)
    local target_row = nil
    if focus_path then
      local fkey = fs.path_key(focus_path)
      for idx, meta in ipairs(result.line_meta.lines) do
        if fs.path_key(meta.path) == fkey then
          target_row = idx
          break
        end
      end
    end
    local cur = vim.api.nvim_win_get_cursor(win)
    local row = target_row or math.min(cur[1], math.max(1, #result.lines))
    pcall(vim.api.nvim_win_set_cursor, win, { row, 0 })
  end

  if async_uncached then
    local cache = state.git_ignore_cache
    fs.check_git_ignored_batch_async(async_uncached, function(ignored_keys)
      local any_ignored = false
      for i = 1, #async_uncached do
        local k = fs.path_key(async_uncached[i])
        local is_ignored = ignored_keys[k] == true
        cache[k] = is_ignored
        if is_ignored then
          any_ignored = true
        end
      end
      if
        any_ignored
        and state.render_gen == gen
        and state.git_ignore_cache == cache
        and not state.show_hidden
        and vim.api.nvim_buf_is_valid(buf)
        and not vim.bo[buf].modified
      then
        local cur_win = vim.fn.bufwinid(buf)
        local cur_focus = focus_path
        if not cur_focus and cur_win ~= -1 and vim.api.nvim_win_is_valid(cur_win) then
          local cur_row = vim.api.nvim_win_get_cursor(cur_win)[1]
          local cur_meta = state.line_meta and state.line_meta.lines and state.line_meta.lines[cur_row]
          cur_focus = cur_meta and cur_meta.path or nil
        end
        render_buffer(state, cur_focus)
      end
    end)
  end
end

---@param a string[]
---@param b string[]
---@return boolean
local function lines_equal(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

---@param state table
---@param pasted? { first: integer, last: integer }
local function on_text_changed(state, pasted)
  if state.reformatting then
    return
  end
  local buf = state.buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local cur_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local new_lines, new_meta = renderer.reformat_lines(cur_lines, state.roots, state.line_meta, pasted)
  state.line_meta = new_meta

  if not lines_equal(cur_lines, new_lines) then
    local win = vim.fn.bufwinid(buf)
    local cursor = (win ~= -1 and vim.api.nvim_win_is_valid(win)) and vim.api.nvim_win_get_cursor(win) or nil

    state.reformatting = true
    pcall(function()
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, new_lines)
    end)
    state.reformatting = false

    if cursor and win ~= -1 and vim.api.nvim_win_is_valid(win) and #new_lines > 0 then
      local row = math.max(1, math.min(cursor[1], #new_lines))
      local col = math.min(cursor[2], #new_lines[row])
      pcall(vim.api.nvim_win_set_cursor, win, { row, col })
    end
  end

  apply_decorations(buf, new_meta)
end

---@param ops table[]
---@return string
local function format_plan_summary(ops)
  local lines = {
    ("Apply %d filesystem operation(s)?"):format(#ops),
    "",
  }
  for i = 1, #ops do
    local op = ops[i]
    local suffix = op.is_dir and "/" or ""
    if op.op == "create" then
      lines[#lines + 1] = "  CREATE " .. op.target .. suffix
    elseif op.op == "move" then
      lines[#lines + 1] = "  MOVE   " .. op.src .. suffix .. " -> " .. op.dst .. suffix
    elseif op.op == "copy" then
      lines[#lines + 1] = "  COPY   " .. op.src .. suffix .. " -> " .. op.dst .. suffix
    elseif op.op == "delete" then
      lines[#lines + 1] = "  DELETE " .. op.target .. suffix
    end
  end
  return table.concat(lines, "\n")
end

---@param state table
---@param config table
local function write_buffer(state, config)
  local buf = state.buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local cur_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local after_entries = renderer.parse(cur_lines, state.roots, state.line_meta)
  local ops, err = planner.plan(state.visible_entries, after_entries, {
    is_windows = fs.is_windows(),
  })
  if err then
    vim.notify("tree.nvim: " .. err, vim.log.levels.ERROR)
    return
  end

  if not ops or #ops == 0 then
    vim.bo[buf].modified = false
    vim.notify("tree.nvim: No changes", vim.log.levels.INFO)
    return
  end

  local summary = format_plan_summary(ops)
  local confirmed = true
  if type(config.confirm) == "function" then
    confirmed = not not config.confirm(ops, summary)
  elseif config.confirm ~= false then
    local choice = vim.fn.confirm(summary, "&Yes\n&No", 2)
    confirmed = (choice == 1)
  end

  if not confirmed then
    return
  end

  local ok, exec_err = fs.execute_plan(ops)
  if not ok then
    vim.notify("tree.nvim: execution failed: " .. tostring(exec_err), vim.log.levels.ERROR)
  else
    vim.notify(("tree.nvim: Applied %d operation(s)"):format(#ops), vim.log.levels.INFO)
  end

  -- Refresh expanded_set paths if directories were moved, then re-render from disk.
  for _, op in ipairs(ops) do
    if op.op == "move" and op.is_dir then
      local sk = fs.path_key(op.src)
      if state.expanded_set[sk] then
        state.expanded_set[sk] = nil
        state.expanded_set[fs.path_key(op.dst)] = true
      end
    elseif op.op == "delete" and op.is_dir then
      state.expanded_set[fs.path_key(op.target)] = nil
    end
  end

  state.git_ignore_cache = nil
  render_buffer(state)
end

---@param win integer
---@param state table
local function close_tree_window(win, state)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local tab_wins = vim.api.nvim_tabpage_list_wins(0)
  if #tab_wins > 1 then
    vim.api.nvim_win_close(win, false)
    return
  end
  if state.prev_buf and vim.api.nvim_buf_is_valid(state.prev_buf) and state.prev_buf ~= state.buf then
    vim.api.nvim_win_set_buf(win, state.prev_buf)
  else
    vim.cmd("enew")
  end
end

local UNSAVED_CHANGES_WARN = "tree.nvim: Unsaved changes. Run :w to apply or refresh to discard."

---@param state table
local function on_enter(state)
  local buf = state.buf
  local win = vim.api.nvim_get_current_win()
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local meta = state.line_meta and state.line_meta.lines and state.line_meta.lines[row]
  if not meta then
    return
  end

  if meta.is_dir then
    if meta.is_root and #state.roots == 1 then
      return
    end
    if vim.bo[buf].modified then
      vim.notify(UNSAVED_CHANGES_WARN, vim.log.levels.WARN)
      return
    end
    local key = fs.path_key(meta.path)
    if state.expanded_set[key] then
      state.expanded_set[key] = nil
    else
      state.expanded_set[key] = true
    end
    render_buffer(state, meta.path)
    return
  end

  -- Open file in previous window (if opened in a split) or current window.
  local target_win = win
  if
    state.origin_win
    and state.origin_win ~= win
    and vim.api.nvim_win_is_valid(state.origin_win)
    and not states[vim.api.nvim_win_get_buf(state.origin_win)]
  then
    target_win = state.origin_win
  end

  vim.api.nvim_set_current_win(target_win)
  vim.cmd.edit(vim.fn.fnameescape(meta.path))
end

---@param state table
local function on_parent(state)
  local buf = state.buf
  if vim.bo[buf].modified then
    vim.notify(UNSAVED_CHANGES_WARN, vim.log.levels.WARN)
    return
  end

  if state.is_workspace then
    -- Stay at workspace multi-root top.
    return
  end

  if state.workspace_roots and #state.workspace_roots > 0 then
    state.roots = state.workspace_roots
    state.is_workspace = true
    for _, r in ipairs(state.roots) do
      state.expanded_set[fs.path_key(r.path)] = true
    end
    render_buffer(state)
    return
  end

  local cur_root = state.roots[1] and state.roots[1].path
  if not cur_root or cur_root == "" then
    return
  end
  local parent = fs.dirname(cur_root)
  if parent == "" or parent == cur_root then
    return
  end
  state.roots = {
    {
      name = fs.basename(parent),
      path = parent,
    },
  }
  render_buffer(state, cur_root)
end

---@param state table
local function on_paste(state)
  local buf = state.buf
  local win = vim.api.nvim_get_current_win()
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
  local reg = vim.v.register
  local count = vim.v.count1
  local linewise = vim.fn.getregtype(reg) == "V"
  local meta = state.line_meta and state.line_meta.lines and state.line_meta.lines[row]

  -- A linewise put on a collapsed directory opens it and pastes inside.
  if linewise and line:find("▸ ", 1, true) then
    if meta and meta.is_dir and not vim.bo[buf].modified then
      state.expanded_set[fs.path_key(meta.path)] = true
      render_buffer(state, meta.path)
    else
      local opened = line:gsub("▸ ", "▾ ", 1)
      vim.api.nvim_buf_set_lines(buf, row - 1, row, false, { opened })
    end
  end

  local first = vim.api.nvim_win_get_cursor(win)[1] + 1
  local before = vim.api.nvim_buf_line_count(buf)
  local count_prefix = count > 1 and tostring(count) or ""
  local paste_cmd = (reg and reg ~= "" and ('"' .. reg .. count_prefix .. "p")) or (count_prefix .. "p")
  state.reformatting = true
  local ok, err = pcall(vim.cmd, "normal! " .. paste_cmd)
  state.reformatting = false
  if not ok then
    vim.notify("tree.nvim: " .. tostring(err), vim.log.levels.WARN)
    return
  end
  local added = vim.api.nvim_buf_line_count(buf) - before
  local pasted = linewise and added > 0 and { first = first, last = first + added - 1 } or nil
  on_text_changed(state, pasted)
  local parent = pasted and state.line_meta.lines[first - 1]
  if parent and parent.is_dir and parent.is_expanded then
    state.expanded_set[fs.path_key(parent.path)] = true
  end
end

---@return integer|nil win, table|nil state
local function find_open_tree_win()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local b = vim.api.nvim_win_get_buf(win)
    if states[b] then
      return win, states[b]
    end
  end
  return nil, nil
end

---@param buf integer
---@param state table
---@param config table
local function setup_buffer(buf, state, config)
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].swapfile = false
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].modifiable = true

  local group = vim.api.nvim_create_augroup("tree_nvim_buf_" .. tostring(buf), { clear = true })

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    buffer = buf,
    callback = function()
      apply_window_options(vim.api.nvim_get_current_win())
    end,
  })

  vim.api.nvim_create_autocmd("TextChanged", {
    group = group,
    buffer = buf,
    callback = function()
      on_text_changed(state)
    end,
  })

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    buffer = buf,
    callback = function()
      write_buffer(state, config)
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      states[buf] = nil
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })

  -- Set filetype last so FileType autocmds see registered buffer state.
  vim.bo[buf].filetype = "tree"
end

---@param dir? string
---@param config table
---@return integer buf, integer win
function M.open(dir, config)
  local origin_win = vim.api.nvim_get_current_win()
  local prev_buf = vim.api.nvim_win_get_buf(origin_win)
  local origin_path = (vim.bo[prev_buf].buftype == "" and vim.api.nvim_buf_get_name(prev_buf)) or nil

  local target_hint = origin_path
  local open_dir = dir
  if type(dir) == "string" and dir ~= "" then
    local norm_dir = fs.normalize_path(dir)
    if fs.exists(norm_dir) and not fs.is_dir(norm_dir) then
      target_hint = norm_dir
      open_dir = fs.dirname(norm_dir)
    end
  end

  local roots, is_workspace = ws_integration.resolve_roots(open_dir)
  local existing_win, existing_state = find_open_tree_win()

  if existing_win and existing_state then
    vim.api.nvim_set_current_win(existing_win)
    if vim.bo[existing_state.buf].modified then
      vim.notify(UNSAVED_CHANGES_WARN, vim.log.levels.WARN)
      return existing_state.buf, existing_win
    end
    if open_dir and open_dir ~= "" then
      existing_state.roots = roots
      existing_state.is_workspace = false
    elseif is_workspace then
      existing_state.roots = roots
      existing_state.is_workspace = true
      existing_state.workspace_roots = roots
      for _, r in ipairs(roots) do
        existing_state.expanded_set[fs.path_key(r.path)] = true
      end
    end
    local focus_path = reveal_in_roots(existing_state.roots, existing_state.expanded_set, target_hint)
    render_buffer(existing_state, focus_path)
    return existing_state.buf, existing_win
  end

  if type(config.open_cmd) == "string" and config.open_cmd ~= "" then
    vim.cmd(config.open_cmd)
  end

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, buf)

  local expanded_set = saved_expanded_set
  if is_workspace then
    for _, r in ipairs(roots) do
      expanded_set[fs.path_key(r.path)] = true
    end
  end

  local focus_path = reveal_in_roots(roots, expanded_set, target_hint)

  local state = {
    buf = buf,
    roots = roots,
    is_workspace = is_workspace,
    workspace_roots = is_workspace and roots or nil,
    expanded_set = expanded_set,
    show_hidden = config.show_hidden,
    registry = nil,
    visible_entries = {},
    line_meta = { lines = {}, by_id = {} },
    origin_win = origin_win,
    prev_buf = prev_buf,
    reformatting = false,
  }
  states[buf] = state

  setup_buffer(buf, state, config)
  apply_window_options(win)
  render_buffer(state, focus_path)

  return buf, win
end

---@param dir? string
---@param config table
function M.toggle(dir, config)
  local win, state = find_open_tree_win()
  if win and state then
    close_tree_window(win, state)
    return
  end
  M.open(dir, config)
end

function M.enter()
  local state = states[vim.api.nvim_get_current_buf()]
  if state then
    on_enter(state)
  end
end

function M.parent()
  local state = states[vim.api.nvim_get_current_buf()]
  if state then
    on_parent(state)
  end
end

function M.refresh()
  local state = states[vim.api.nvim_get_current_buf()]
  if state then
    fs.clear_git_root_cache()
    state.git_ignore_cache = nil
    render_buffer(state)
  end
end

function M.close()
  local state = states[vim.api.nvim_get_current_buf()]
  if state then
    close_tree_window(vim.api.nvim_get_current_win(), state)
  end
end

function M.paste()
  local state = states[vim.api.nvim_get_current_buf()]
  if state then
    on_paste(state)
  end
end

function M.toggle_hidden()
  local buf = vim.api.nvim_get_current_buf()
  local state = states[buf]
  if not state then
    return
  end
  if vim.bo[buf].modified then
    vim.notify(UNSAVED_CHANGES_WARN, vim.log.levels.WARN)
    return
  end

  local row = vim.api.nvim_win_get_cursor(0)[1]
  local entry = state.line_meta.lines[row]
  state.show_hidden = not state.show_hidden
  render_buffer(state, entry and entry.path)
end

function M.open_external()
  local state = states[vim.api.nvim_get_current_buf()]
  if not state then
    return
  end

  local entry = state.line_meta.lines[vim.api.nvim_win_get_cursor(0)[1]]
  if not entry or not fs.exists(entry.path) then
    vim.notify("tree.nvim: No existing file or directory on this line.", vim.log.levels.WARN)
    return
  end

  local _, err = vim.ui.open(entry.path)
  if err then
    vim.notify("tree.nvim: " .. err, vim.log.levels.ERROR)
  end
end

---@param buf integer
---@return table|nil
function M.get_state(buf)
  return states[buf]
end

return M
