local M = {}

---@param text string
---@return string
function M.strip_bom(text)
  if text:sub(1, 3) == "\239\187\191" then
    return text:sub(4)
  end
  return text
end

---@param text string
---@return string|nil, string|nil
function M.strip_comments(text)
  local out = {}
  local i = 1
  local len = #text
  local in_string = false
  local escaped = false

  while i <= len do
    local ch = text:sub(i, i)
    if in_string then
      out[#out + 1] = ch
      if escaped then
        escaped = false
      elseif ch == "\\" then
        escaped = true
      elseif ch == '"' then
        in_string = false
      end
      i = i + 1
    else
      if ch == '"' then
        in_string = true
        out[#out + 1] = ch
        i = i + 1
      elseif ch == "/" and i < len then
        local nxt = text:sub(i + 1, i + 1)
        if nxt == "/" then
          i = i + 2
          while i <= len do
            local c = text:sub(i, i)
            if c == "\n" then
              out[#out + 1] = "\n"
              i = i + 1
              break
            end
            i = i + 1
          end
        elseif nxt == "*" then
          i = i + 2
          local closed = false
          while i < len do
            if text:sub(i, i) == "*" and text:sub(i + 1, i + 1) == "/" then
              i = i + 2
              closed = true
              break
            end
            if text:sub(i, i) == "\n" then
              out[#out + 1] = "\n"
            end
            i = i + 1
          end
          if not closed then
            return nil, "unterminated block comment"
          end
          out[#out + 1] = " "
        else
          out[#out + 1] = ch
          i = i + 1
        end
      else
        out[#out + 1] = ch
        i = i + 1
      end
    end
  end

  return table.concat(out), nil
end

---@param text string
---@return string
function M.strip_trailing_commas(text)
  local out = {}
  local i = 1
  local len = #text
  local in_string = false
  local escaped = false

  while i <= len do
    local ch = text:sub(i, i)
    if in_string then
      out[#out + 1] = ch
      if escaped then
        escaped = false
      elseif ch == "\\" then
        escaped = true
      elseif ch == '"' then
        in_string = false
      end
      i = i + 1
    else
      if ch == '"' then
        in_string = true
        out[#out + 1] = ch
        i = i + 1
      elseif ch == "," then
        local j = i + 1
        while j <= len do
          local ws = text:sub(j, j)
          if ws ~= " " and ws ~= "\t" and ws ~= "\r" and ws ~= "\n" then
            break
          end
          j = j + 1
        end
        local next_non_ws = j <= len and text:sub(j, j) or ""
        if next_non_ws ~= "]" and next_non_ws ~= "}" then
          out[#out + 1] = ch
        end
        i = i + 1
      else
        out[#out + 1] = ch
        i = i + 1
      end
    end
  end

  return table.concat(out)
end

---@param text string
---@return string|nil, string|nil
function M.preprocess(text)
  if type(text) ~= "string" then
    return nil, "JSONC input must be a string"
  end

  local without_bom = M.strip_bom(text)
  local no_comments, comment_err = M.strip_comments(without_bom)
  if not no_comments then
    return nil, comment_err
  end

  return M.strip_trailing_commas(no_comments), nil
end

---@param text string
---@param json_decode fun(input: string): any
---@return table|nil, string|nil
function M.decode(text, json_decode)
  if type(json_decode) ~= "function" then
    return nil, "json_decode function is required"
  end

  local cleaned, err = M.preprocess(text)
  if not cleaned then
    return nil, err
  end

  local ok, decoded = pcall(json_decode, cleaned)
  if not ok then
    return nil, tostring(decoded)
  end
  if type(decoded) ~= "table" then
    return nil, "workspace JSON root must be an object"
  end
  return decoded, nil
end

return M
