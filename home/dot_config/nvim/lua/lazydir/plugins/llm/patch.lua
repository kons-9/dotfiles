local M = {}

local function strip_vim_nil(t)
    if type(t) ~= "table" then
        return t
    end
    for k, v in pairs(t) do
        if v == vim.NIL then
            t[k] = nil
        elseif type(v) == "table" then
            strip_vim_nil(v)
        end
    end
    return t
end

-- pi-acp は ACP の configOptions で未設定の description に JSON の null（vim.NIL）を返すため、
-- `/acp_session_options` の文字列連結でエラーになるのを防ぐために vim.NIL を除去する。
function M.setup()
    local acp = require("codecompanion.acp")
    if acp._pi_strip_nil_patched then
        return
    end
    local orig_apply = acp._apply_config_options
    if type(orig_apply) ~= "function" then
        return
    end
    acp._pi_strip_nil_patched = true
    acp._apply_config_options = function(self, config_options)
        return orig_apply(self, strip_vim_nil(config_options))
    end
end

return M
