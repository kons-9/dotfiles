-- Neovim buffer region capture and extmark-tracked safe replacement.
local M = {}

local ns = vim.api.nvim_create_namespace("llm_ime_region")

local function attach_mark(reg)
    if reg.kind == "text" then
        reg.mark_id = vim.api.nvim_buf_set_extmark(reg.bufnr, ns, reg.s_row, reg.s_col, {
            end_row = reg.e_row,
            end_col = reg.e_col,
            right_gravity = true,
            end_right_gravity = false,
        })
    else
        local last_row = math.max(reg.s_row, reg.e_row - 1)
        local last_line = vim.api.nvim_buf_get_lines(reg.bufnr, last_row, last_row + 1, false)[1] or ""
        reg.mark_id = vim.api.nvim_buf_set_extmark(reg.bufnr, ns, reg.s_row, 0, {
            end_row = last_row,
            end_col = #last_line,
            right_gravity = true,
            end_right_gravity = false,
        })
    end
    return reg
end

function M.release(region)
    if region and region.mark_id and region.bufnr and vim.api.nvim_buf_is_valid(region.bufnr) then
        pcall(vim.api.nvim_buf_del_extmark, region.bufnr, ns, region.mark_id)
        region.mark_id = nil
    end
end

function M.capture(mode, range)
    local bufnr = vim.api.nvim_get_current_buf()
    if type(range) == "table" and type(range.line1) == "number" and type(range.line2) == "number" then
        local l1, l2 = range.line1, range.line2
        if l1 > l2 then
            l1, l2 = l2, l1
        end
        local s_row, e_row = math.max(0, l1 - 1), math.max(1, l2)
        local lines = vim.api.nvim_buf_get_lines(bufnr, s_row, e_row, false)
        return attach_mark({
            bufnr = bufnr,
            kind = "lines",
            s_row = s_row,
            e_row = e_row,
            text = table.concat(lines, "\n"),
        })
    end

    if mode == "v" then
        local p1 = vim.fn.getpos("v")
        local p2 = vim.fn.getpos(".")
        local s_row, s_col = p1[2] - 1, p1[3] - 1
        local e_row, e_col = p2[2] - 1, p2[3] - 1
        if s_row > e_row or (s_row == e_row and s_col > e_col) then
            s_row, s_col, e_row, e_col = e_row, e_col, s_row, s_col
        end
        local end_line = vim.api.nvim_buf_get_lines(bufnr, e_row, e_row + 1, false)[1] or ""
        if e_col < #end_line then
            local char_len = vim.str_utf_end(end_line, e_col + 1)
            e_col = math.min(#end_line, e_col + 1 + char_len)
        else
            e_col = #end_line
        end
        local lines = vim.api.nvim_buf_get_text(bufnr, s_row, s_col, e_row, e_col, {})
        return attach_mark({
            bufnr = bufnr,
            kind = "text",
            s_row = s_row,
            s_col = s_col,
            e_row = e_row,
            e_col = e_col,
            text = table.concat(lines, "\n"),
        })
    end

    local s_row, e_row
    if mode == "V" or mode == "\22" then
        local l1 = vim.fn.line("v")
        local l2 = vim.fn.line(".")
        if l1 > l2 then
            l1, l2 = l2, l1
        end
        s_row, e_row = l1 - 1, l2
    else
        local row = vim.api.nvim_win_get_cursor(0)[1] - 1
        s_row, e_row = row, row + 1
    end
    local lines = vim.api.nvim_buf_get_lines(bufnr, s_row, e_row, false)
    return attach_mark({
        bufnr = bufnr,
        kind = "lines",
        s_row = s_row,
        e_row = e_row,
        text = table.concat(lines, "\n"),
    })
end

function M.exit_visual(mode)
    if mode == "v" or mode == "V" or mode == "\22" then
        local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
        vim.api.nvim_feedkeys(esc, "nx", false)
    end
end

function M.replace(region, new_text)
    if not vim.api.nvim_buf_is_valid(region.bufnr) then
        return false, "buffer closed"
    end

    local s_row, s_col, e_row, e_col = region.s_row, region.s_col or 0, region.e_row, region.e_col or 0
    if region.mark_id then
        local pos = vim.api.nvim_buf_get_extmark_by_id(region.bufnr, ns, region.mark_id, { details = true })
        M.release(region)
        if pos and #pos >= 2 and pos[3] then
            s_row = pos[1]
            s_col = pos[2]
            e_row = pos[3].end_row or s_row
            e_col = pos[3].end_col or s_col
            if region.kind == "lines" then
                e_row = e_row + 1
            end
        end
    end

    if not vim.bo[region.bufnr].modifiable then
        return false, "buffer is not modifiable; skipped replace"
    end

    local new_lines = vim.split(new_text, "\n", { plain = true })
    if region.kind == "text" then
        local ok_get, cur_lines = pcall(vim.api.nvim_buf_get_text, region.bufnr, s_row, s_col, e_row, e_col, {})
        if not ok_get then
            return false, "target text changed during conversion; skipped replace"
        end
        local cur = table.concat(cur_lines, "\n")
        if cur ~= region.text then
            return false, "target text changed during conversion; skipped replace"
        end
        local ok_set, err_set = pcall(vim.api.nvim_buf_set_text, region.bufnr, s_row, s_col, e_row, e_col, new_lines)
        if not ok_set then
            return false, "failed to replace text: " .. tostring(err_set)
        end
        return true, nil
    end

    local ok_get, cur_lines = pcall(vim.api.nvim_buf_get_lines, region.bufnr, s_row, e_row, false)
    if not ok_get then
        return false, "target line changed during conversion; skipped replace"
    end
    local cur = table.concat(cur_lines, "\n")
    if cur ~= region.text then
        return false, "target line changed during conversion; skipped replace"
    end
    local ok_set, err_set = pcall(vim.api.nvim_buf_set_lines, region.bufnr, s_row, e_row, false, new_lines)
    if not ok_set then
        return false, "failed to replace lines: " .. tostring(err_set)
    end
    return true, nil
end

return M
