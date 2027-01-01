-- Parse assistant output as data, never as editor commands or HTML.
local M = {}

local inline_styles = {
  strong_emphasis = "ChatPreviewStrong",
  emphasis = "ChatPreviewEmphasis",
  strikethrough = "ChatPreviewStrike",
}

local function root(text, lang)
  local ok, node = pcall(function()
    return vim.treesitter.get_string_parser(text, lang):parse()[1]:root()
  end)
  return ok and node or nil
end

local function web_url(url)
  return url:match("^https?://[^%s%c]+$") and url or nil
end

local function has_inline_markup(text)
  if text:find("[`*~%[<\\]") then return true end
  local pos = 1
  while true do
    local first, last = text:find("_+", pos)
    if not first then return false end
    local prev = first > 1 and text:sub(first - 1, first - 1) or ""
    local next_ch = last < #text and text:sub(last + 1, last + 1) or ""
    -- Underscores strictly flanked by ASCII alphanumeric characters on both sides
    -- (e.g. snake_case) cannot open or close CommonMark emphasis.
    if not (prev:match("^[0-9A-Za-z]$") and next_ch:match("^[0-9A-Za-z]$")) then return true end
    pos = last + 1
  end
end

function M.inline(text)
  if not has_inline_markup(text) then return { { text = text } } end
  local tree = root(text, "markdown_inline")
  if not tree then return { { text = text } } end
  local chunks = {}
  local function emit(value, hl, url)
    if value ~= "" then chunks[#chunks + 1] = { text = value, hl = hl, url = url } end
  end

  local visit
  local function children(node, first, last, hl, url, skip_delimiters)
    local col = first
    for child in node:iter_children() do
      local _, from, _, to = child:range()
      emit(text:sub(col + 1, from), hl, url)
      if not (skip_delimiters and child:type() == "emphasis_delimiter") then visit(child, hl, url) end
      col = to
    end
    emit(text:sub(col + 1, last), hl, url)
  end

  visit = function(node, hl, url)
    local _, first, _, last = node:range()
    local raw, kind = text:sub(first + 1, last), node:type()
    if inline_styles[kind] then
      children(node, first, last, inline_styles[kind], url, true)
    elseif kind == "code_span" then
      local _, content = raw:match("^(`+)(.-)%1$")
      if content then
        if content:match("^ .* $") and content:find("%S") then content = content:sub(2, -2) end
        emit(content, "ChatPreviewInlineCode", url)
      else
        emit(raw, hl, url)
      end
    elseif kind == "inline_link" then
      local label, target
      for child in node:iter_children() do
        if child:type() == "link_text" then label = child end
        if child:type() == "link_destination" then
          target = vim.treesitter.get_node_text(child, text)
          target = web_url(target:match("^<(.*)>$") or target)
        end
      end
      if label and target then
        local _, from, _, to = label:range()
        children(label, from, to, "ChatPreviewLink", target)
      else
        emit(raw, hl, url) -- Keep local/unsupported destinations visible as text.
      end
    elseif kind == "uri_autolink" and web_url(raw:sub(2, -2)) then
      emit(raw:sub(2, -2), "ChatPreviewLink", raw:sub(2, -2))
    elseif kind == "backslash_escape" then
      emit(raw:sub(2), hl, url)
    else
      emit(raw, hl, url)
    end
  end

  children(tree, 0, #text)
  return chunks
end

-- Use the block parser for GFM tables (including escaped pipes). Only replace
-- standalone tables; nested containers still use the ordinary line renderer.
function M.tables(text)
  local tables = {}
  if not text:find("|", 1, true) then return tables end
  local tree = root(text, "markdown")
  if not tree then return tables end
  local function visit(node)
    local kind = node:type()
    if kind == "pipe_table" then
      local start, col, last, last_col = node:range()
      if col ~= 0 then return end
      local rows, align = {}, {}
      for row in node:iter_children() do
        local row_kind = row:type()
        if row_kind == "pipe_table_header" or row_kind == "pipe_table_row" then
          local cells = {}
          for cell in row:iter_children() do
            if cell:type() == "pipe_table_cell" then
              local raw = vim.trim(vim.treesitter.get_node_text(cell, text))
              cells[#cells + 1] = M.inline(raw:gsub("\\|", "|"))
            end
          end
          rows[#rows + 1] = cells
        elseif row_kind == "pipe_table_delimiter_row" then
          for cell in row:iter_children() do
            if cell:type() == "pipe_table_delimiter_cell" then
              local rule = vim.trim(vim.treesitter.get_node_text(cell, text))
              align[#align + 1] = rule:sub(-1) == ":" and (rule:sub(1, 1) == ":" and "center" or "right") or "left"
            end
          end
        end
      end
      if rows[1] and #rows[1] > 0 then tables[start + 1] = { last = last + (last_col == 0 and 0 or 1), rows = rows, align = align } end
    elseif kind == "document" or kind == "section" then
      for child in node:iter_children() do visit(child) end
    end
  end
  visit(tree)
  return tables
end

return M
