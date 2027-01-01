-- Safe filesystem helpers built on vim.uv / Lua I/O.
local path_core = require("os_wrapper.core.path")

local M = {}

function M.stat(p)
    if type(p) ~= "string" or p == "" then
        return nil
    end
    return vim.uv.fs_stat(p)
end

function M.exists(p)
    return M.stat(p) ~= nil
end

function M.is_file(p)
    local st = M.stat(p)
    return st ~= nil and st.type == "file"
end

function M.is_dir(p)
    local st = M.stat(p)
    return st ~= nil and st.type == "directory"
end

function M.mkdir_p(dir)
    if type(dir) ~= "string" or dir == "" then
        return false, "empty directory path"
    end
    local call_ok, res = pcall(vim.fn.mkdir, dir, "p")
    if not call_ok then
        return false, tostring(res)
    end
    if res == 0 and not M.is_dir(dir) then
        return false, "failed to create directory: " .. dir
    end
    return true, nil
end

function M.read_file(p)
    local f, err = io.open(p, "rb")
    if not f then
        return nil, err
    end
    local data = f:read("*a")
    f:close()
    return data, nil
end

function M.write_file(p, content)
    local parent = path_core.dirname(p)
    if parent ~= "" and parent ~= "." then
        local ok, merr = M.mkdir_p(parent)
        if not ok then
            return false, merr
        end
    end
    local f, err = io.open(p, "wb")
    if not f then
        return false, err
    end
    local ok, werr = f:write(content or "")
    f:close()
    if not ok then
        return false, werr
    end
    return true, nil
end

function M.read_json(p)
    local raw, err = M.read_file(p)
    if not raw then
        return nil, err
    end
    local ok, decoded = pcall(vim.json.decode, raw)
    if not ok then
        return nil, tostring(decoded)
    end
    return decoded, nil
end

function M.write_json(p, tbl)
    local ok, encoded = pcall(vim.json.encode, tbl)
    if not ok then
        return false, tostring(encoded)
    end
    return M.write_file(p, encoded)
end

function M.unlink(p)
    if not M.exists(p) then
        return true, nil
    end
    local ok, err = vim.uv.fs_unlink(p)
    if not ok then
        return false, err
    end
    return true, nil
end

function M.copy_file(src, dst)
    local parent = path_core.dirname(dst)
    if parent ~= "" and parent ~= "." then
        local ok, merr = M.mkdir_p(parent)
        if not ok then
            return false, merr
        end
    end
    local ok, err = vim.uv.fs_copyfile(src, dst)
    if not ok then
        return false, err
    end
    return true, nil
end

return M
