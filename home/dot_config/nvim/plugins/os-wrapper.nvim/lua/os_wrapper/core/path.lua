-- Pure OS-aware path utilities (no vim.* dependency).
local M = {}

function M.strip_crlf(text)
    if type(text) ~= "string" then
        return ""
    end
    return text:gsub("\r\n", "\n"):gsub("\r", "")
end

function M.normalize(path)
    if type(path) ~= "string" or path == "" then
        return ""
    end
    local p = path:gsub("\\", "/")
    -- Keep UNC prefix //server/share intact while collapsing duplicate slashes elsewhere.
    local unc = p:match("^//")
    if unc then
        p = "//" .. p:sub(3):gsub("/+", "/")
    else
        p = p:gsub("/+", "/")
    end
    -- Strip trailing slash except root "/" or drive root "C:/"
    if #p > 1 and not p:match("^%a:/$") then
        p = p:gsub("/+$", "")
    end
    return p
end

function M.key(path, is_windows)
    local p = M.normalize(path)
    if is_windows then
        return p:lower()
    end
    return p
end

function M.is_abs(path)
    if type(path) ~= "string" or path == "" then
        return false
    end
    local p = path:gsub("\\", "/")
    return p:sub(1, 1) == "/" or p:match("^%a:/") ~= nil
end

function M.join(...)
    local parts = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) == "string" and v ~= "" then
            parts[#parts + 1] = v
        end
    end
    if #parts == 0 then
        return ""
    end
    return M.normalize(table.concat(parts, "/"))
end

function M.dirname(path)
    local p = M.normalize(path)
    if p == "" or p == "/" or p:match("^%a:/$") then
        return p
    end
    local dir = p:match("^(.*)/[^/]+$")
    if not dir or dir == "" then
        return p:sub(1, 1) == "/" and "/" or "."
    end
    if dir:match("^%a:$") then
        return dir .. "/"
    end
    return dir
end

function M.basename(path)
    local p = M.normalize(path)
    if p == "" or p == "/" or p:match("^%a:/$") then
        return p
    end
    return p:match("([^/]+)$") or p
end

function M.shorten_home(path, home, is_windows)
    local p = M.normalize(path)
    local h = M.normalize(home)
    if h == "" then
        return p
    end
    local pk = M.key(p, is_windows)
    local hk = M.key(h, is_windows)
    if pk == hk then
        return "~"
    end
    if pk:sub(1, #hk + 1) == hk .. "/" then
        return "~" .. p:sub(#h + 1)
    end
    return p
end

return M
