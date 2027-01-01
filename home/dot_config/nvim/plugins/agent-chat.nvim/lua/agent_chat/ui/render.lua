local M = {}
local markdown = require("agent_chat.ui.markdown")

local function is_plain_ascii(text)
  return not text:find("[%z\1-\31\127-\255]")
end

local function display_width(text)
  if is_plain_ascii(text) then return #text end
  return vim.fn.strdisplaywidth(text)
end

local function wrap(text, width)
  width = math.max(1, width)
  local rows = {}
  for _, line in ipairs(vim.split(text:gsub("\t", "    "), "\n", { plain = true })) do
    if is_plain_ascii(line) then
      if #line <= width then
        rows[#rows + 1] = line
      else
        for i = 1, #line, width do
          rows[#rows + 1] = line:sub(i, i + width - 1)
        end
      end
    elseif vim.fn.strdisplaywidth(line) <= width then
      rows[#rows + 1] = line
    else
      local part, size = {}, 0
      for _, ch in ipairs(vim.fn.split(line, [[\zs]])) do
        local cells = vim.fn.strdisplaywidth(ch)
        if size > 0 and size + cells > width then
          rows[#rows + 1] = table.concat(part)
          part, size = {}, 0
        end
        part[#part + 1], size = ch, size + cells
      end
      rows[#rows + 1] = table.concat(part)
    end
  end
  return rows
end

local function wrap_tool_title(text, width)
  width = math.max(1, width)
  local rows, line = {}, ""
  for word in text:gmatch("%S+") do
    local joined = line == "" and word or (line .. " " .. word)
    if vim.fn.strdisplaywidth(joined) <= width then
      line = joined
    else
      if line ~= "" then rows[#rows + 1] = line end
      local parts = wrap(word, width)
      line = table.remove(parts)
      vim.list_extend(rows, parts)
    end
  end
  if line ~= "" then rows[#rows + 1] = line end
  return rows
end

local function pad(text, width)
  return text .. string.rep(" ", math.max(0, width - vim.fn.strdisplaywidth(text)))
end

-- Byte ranges must follow the displayed text through wrapping, not the Markdown source.
local function rich_line()
  return { text = "", spans = {}, cells = 0 }
end

local function append(row, text, hl, url, width_cells)
  local first = #row.text
  row.text = row.text .. text
  row.cells = row.cells + (width_cells or display_width(text))
  if hl or url then row.spans[#row.spans + 1] = { start = first, finish = #row.text, hl = hl, url = url } end
end

local function append_line(row, part)
  local offset = #row.text
  append(row, part.text, nil, nil, part.cells)
  for _, span in ipairs(part.spans) do
    row.spans[#row.spans + 1] = { start = offset + span.start, finish = offset + span.finish, hl = span.hl, url = span.url }
  end
end

local function wrap_inline(chunks, width)
  width = math.max(1, width)
  local rows, row = {}, rich_line()
  local function flush()
    rows[#rows + 1], row = row, rich_line()
  end
  for _, chunk in ipairs(chunks) do
    local text = chunk.text:gsub("\t", "    ")
    if is_plain_ascii(text) then
      local len = #text
      if row.cells + len <= width then
        append(row, text, chunk.hl, chunk.url, len)
      else
        local pos = 1
        while pos <= len do
          local space = width - row.cells
          if space <= 0 then
            flush()
            space = width
          end
          local take = math.min(space, len - pos + 1)
          append(row, text:sub(pos, pos + take - 1), chunk.hl, chunk.url, take)
          pos = pos + take
        end
      end
    else
      local text_width = vim.fn.strdisplaywidth(text)
      if row.cells + text_width <= width then
        append(row, text, chunk.hl, chunk.url, text_width)
      else
        local part, cells = {}, 0
        for _, char in ipairs(vim.fn.split(text, [[\zs]])) do
          local size = vim.fn.strdisplaywidth(char)
          if row.cells + cells > 0 and row.cells + cells + size > width then
            if #part > 0 then append(row, table.concat(part), chunk.hl, chunk.url, cells) end
            flush()
            part, cells = {}, 0
          end
          part[#part + 1], cells = char, cells + size
        end
        if #part > 0 then append(row, table.concat(part), chunk.hl, chunk.url, cells) end
      end
    end
  end
  flush()
  return rows
end

local function rich_text(chunks)
  local parts = {}
  for _, chunk in ipairs(chunks or {}) do parts[#parts + 1] = chunk.text end
  return table.concat(parts)
end

local function render_table(table_data, width, emit)
  local prefix = "      "
  local rows, align = table_data.rows, table_data.align
  local count = #rows[1]
  local budget = width - #prefix - 3 * (count - 1) - 1
  if budget < 4 * count then
    -- Too many columns for the current split: keep every value, stacked by row.
    for i = 2, #rows do
      for j = 1, count do
        local label = rich_text(rows[1][j])
        local chunks = { { text = (label ~= "" and label or tostring(j)) .. ": ", hl = "ChatPreviewStrong" } }
        vim.list_extend(chunks, rows[i][j] or {})
        for _, line in ipairs(wrap_inline(chunks, width - #prefix)) do emit(prefix, line) end
      end
      if i < #rows then emit(prefix, rich_line()) end
    end
    if #rows == 1 then
      for _, line in ipairs(wrap_inline({ { text = table.concat(vim.tbl_map(rich_text, rows[1]), " │ ") } }, width - #prefix)) do
        emit(prefix, line, "ChatPreviewTableHeader")
      end
    end
    return
  end

  local widths, total = {}, 0
  for j = 1, count do
    local best = 4
    for _, row in ipairs(rows) do
      best = math.max(best, math.min(budget, vim.fn.strdisplaywidth((rich_text(row[j]):gsub("\t", "    ")))))
      if best == budget then break end
    end
    widths[j], total = best, total + best
  end
  while total > budget do
    local widest = 1
    for j = 2, count do if widths[j] > widths[widest] then widest = j end end
    widths[widest], total = widths[widest] - 1, total - 1
  end

  for i, row in ipairs(rows) do
    local cells, height = {}, 1
    for j = 1, count do
      cells[j] = wrap_inline(row[j] or {}, widths[j])
      height = math.max(height, #cells[j])
    end
    for k = 1, height do
      local line = rich_line()
      for j = 1, count do
        if j > 1 then append(line, " │ ", "ChatPreviewMuted") end
        local cell = cells[j][k] or rich_line()
        local fill = math.max(0, widths[j] - cell.cells)
        local left = align[j] == "right" and fill or align[j] == "center" and math.floor(fill / 2) or 0
        append(line, string.rep(" ", left))
        append_line(line, cell)
        append(line, string.rep(" ", fill - left))
      end
      emit(prefix, line, i == 1 and "ChatPreviewTableHeader" or "ChatPreviewText")
    end
    if i == 1 then
      emit(prefix, { text = table.concat(vim.tbl_map(function(n) return string.rep("─", n) end, widths), "─┼─"), spans = {} }, "ChatPreviewMuted")
    end
  end
end

local function emit_user_bubble(message, width, emit, preview)
  local offset = (message.attachmentOffsets or {})[1]
  local body = offset and message.text:sub(1, offset) or message.text
  local label = " あなた  ·  " .. message.time .. " "
  local bubble_width = vim.fn.strdisplaywidth(label)
  local budget = math.max(bubble_width, math.floor(width * 0.65)) - 2
  local clipped
  if preview then
    body = vim.trim(body):gsub("\r\n", "\n"):gsub("[%z\1-\8\11-\31\127]", " ")
    if body == "" and offset then body = "（添付のみ）" end
    -- Only the first two screen lines can be visible in the fixed header.
    local prefix = vim.fn.strcharpart(body, 0, budget * 2, true)
    clipped, body = #prefix < #body, prefix
  end
  local lines = body == "" and {} or wrap(body, budget)
  if preview and (clipped or #lines > 2) then
    local last = math.min(#lines, 2)
    lines = vim.list_slice(lines, 1, last)
    local suffix = "…"
    lines[last] = wrap(lines[last], budget - vim.fn.strdisplaywidth(suffix))[1] .. suffix
  end
  for _, line in ipairs(lines) do
    bubble_width = math.max(bubble_width, vim.fn.strdisplaywidth(line) + 2)
  end
  local margin = math.max(0, width - bubble_width - 3)
  local indent = string.rep(" ", margin)
  emit(indent .. pad(label, bubble_width), "ChatPreviewUserTitle", margin)
  for _, line in ipairs(lines) do
    emit(indent .. pad(" " .. line, bubble_width), "ChatPreviewUser", margin)
  end
end

function M.prompt_preview(message, width)
  local rows = {}
  emit_user_bubble(message, width, function(text, hl, col)
    rows[#rows + 1] = { text = text, hl = hl, col = col }
  end, true)
  return rows
end

-- This accepts *one* message. The receipt log and following messages never go
-- through the same Markdown state. The visible transcript is a plain buffer.
function M.turn(message, width, tool_rows, expanded)
  local rows = {}
  local function emit(text, hl, col)
    rows[#rows + 1] = { text = text, hl = hl, col = col or 0 }
  end
  local function emit_rich(prefix, line, hl)
    emit(prefix .. line.text, hl or "ChatPreviewText")
    local row = rows[#rows]
    row.spans = {}
    for _, span in ipairs(line.spans) do
      row.spans[#row.spans + 1] = { start = #prefix + span.start, finish = #prefix + span.finish, hl = span.hl, url = span.url }
    end
  end

  local fence
  local function emit_body(line)
    if message.streaming then
      for _, part in ipairs(wrap(line, width - 9)) do emit("      " .. part, "ChatPreviewText") end
      return
    end
    local run, suffix = line:match("^ ? ? ?([`~]+)(.*)$")
    local symbol = run and run:sub(1, 1)
    local delimiter = run and #run >= 3 and run == symbol:rep(#run)
    if fence then
      if delimiter and symbol == fence:sub(1, 1) and #run >= #fence and suffix:match("^%s*$") then
        fence = nil
      else
        for _, part in ipairs(wrap(line, width - 10)) do
          emit("      " .. pad("  " .. part, width - 9), "ChatPreviewCode", 6)
        end
      end
    elseif delimiter and (symbol ~= "`" or not suffix:find("`", 1, true)) then
      fence = run
      local language = vim.trim(suffix):match("^%S+") or "コード"
      for _, part in ipairs(wrap(language, width - 10)) do
        emit("      " .. pad("  " .. part, width - 9), "ChatPreviewCodeTitle", 6)
      end
    else
      local heading = line:match("^ ? ? ?#+%s+(.+)$")
      local indent, item = line:match("^(%s*)[-*+]%s+(.+)$")
      local numbered_indent, number, ordered = line:match("^(%s*)(%d+[.)])%s+(.+)$")
      local quote = line:match("^ ? ? ?> ?(.*)$")
      local prefix, hanging = "      ", nil
      local text, hl = line, "ChatPreviewText"
      if heading then
        text, hl = heading:gsub("%s+#+%s*$", ""), "ChatPreviewHeading"
      elseif item or ordered then
        local leading = math.min(#(indent or numbered_indent), 8)
        local bullet = number or "•"
        prefix = prefix .. string.rep(" ", leading) .. bullet .. " "
        hanging = "      " .. string.rep(" ", leading + vim.fn.strdisplaywidth(bullet) + 1)
        text = item or ordered
        local checked, task = text:match("^%[([ xX])%]%s+(.+)$")
        if checked then text = (checked == " " and "☐ " or "☑ ") .. task end
      elseif quote then
        prefix, text, hl = prefix .. "│ ", quote, "ChatPreviewQuote"
      elseif line:match("^ ? ? ?[-*_]%s*[-*_]%s*[-*_][%s*_%-]*$") then
        local rule = line:gsub("%s", "")
        if rule == rule:sub(1, 1):rep(#rule) then
          emit("      " .. string.rep("─", math.max(1, width - 9)), "ChatPreviewMuted")
          return
        end
      end
      for i, part in ipairs(wrap_inline(markdown.inline(text), width - vim.fn.strdisplaywidth(prefix) - 2)) do
        emit_rich(i > 1 and (hanging or prefix) or prefix, part, hl)
      end
    end
  end
  local function emit_text(text, after_tool, before_tool)
    -- A tool row already breaks the line. Leave deliberate blank lines intact.
    if after_tool then text = text:gsub("^\r?\n", "") end
    if before_tool then text = text:gsub("\r?\n$", "") end
    if text == "" then return end
    local lines = vim.split(text, "\n", { plain = true })
    local tables = not message.streaming and markdown.tables(text) or {}
    local i = 1
    while i <= #lines do
      local table_data = not fence and tables[i]
      if table_data then
        render_table(table_data, width, emit_rich)
        i = table_data.last + 1
      else
        emit_body(lines[i])
        i = i + 1
      end
    end
    if fence then
      emit("      !  未閉じのコードブロック（この発言のみ）", "ChatPreviewWarning")
      fence = nil
    end
  end

  local text = message.text
  if message.role == "user" then
    emit_user_bubble(message, width, emit)
    local offsets = message.attachmentOffsets or {}
    for i, offset in ipairs(offsets) do
      local label_start = offset + 3 -- skip the blank-line separator (Lua indexes from 1)
      local label_end = text:find("\n", label_start, true)
      local key = "attachment:" .. i
      local open = expanded and expanded[key]
      local title = (open and "v 添付: " or "> 添付: ") .. text:sub(label_start, label_end - 1):gsub("%c", " ")
      for _, line in ipairs(wrap_tool_title(title, width - 8)) do
        emit("   " .. line, "ChatPreviewActivity")
        rows[#rows].fold = key
      end
      if open then emit_text(text:sub(label_end + 1, offsets[i + 1] or #text), false, false) end
    end
    return rows
  end

  emit("   •  " .. (message.agent or "Pi") .. "  ·  " .. message.time, "ChatPreviewAgent")
  local offsets = message.toolOffsets or {}
  local consumed, last_tool = 0, nil
  for _, tool_row in ipairs(tool_rows or {}) do
    if last_tool ~= tool_row.tool_index then
      local target = offsets[tool_row.tool_index]
      -- Old broker snapshots have no offsets: keep their previous text-then-tools layout.
      local offset = type(target) == "number" and target % 1 == 0 and math.min(#text, math.max(consumed, target)) or #text
      -- Never cut a UTF-8 character even if an adapter split a surrogate pair.
      while offset < #text do
        local next_byte = text:byte(offset + 1)
        if next_byte < 128 or next_byte >= 192 then break end
        offset = offset + 1
      end
      emit_text(text:sub(consumed + 1, offset), last_tool ~= nil, offset < #text)
      consumed, last_tool = offset, tool_row.tool_index
    end
    local prefix = string.rep(" ", 6 + 2 * tool_row.depth)
    -- Keep all summary fields visible in a narrow chat split. Every wrapped
    -- part of a fold header can be used to expand/collapse it.
    local wrap_row = tool_row.key and wrap_tool_title or wrap
    for i, part in ipairs(wrap_row(tool_row.text, width - #prefix - 2)) do
      emit(prefix .. (i > 1 and tool_row.key and "  " or "") .. part, tool_row.hl)
      rows[#rows].fold = tool_row.key
    end
  end
  emit_text(text:sub(consumed + 1), last_tool ~= nil, false)
  return rows
end

return M
