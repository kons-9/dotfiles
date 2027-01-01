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

-- `#{selection}` の展開結果がコードブロック閉じフェンス（````）で改行なしに終わるため、
-- 後続テキストと同一行に結合されて（例: ````selection ...）Markdown のコードブロックが閉じず
-- 以降のハイライトが全崩れするのを防ぐ。
local function patch_selection_newline()
    local ok, selection = pcall(require, "codecompanion.interactions.shared.editor_context.selection")
    if not ok or selection._pi_trailing_newline_patched then
        return
    end
    local orig_render = selection.chat_render
    if type(orig_render) ~= "function" then
        return
    end
    selection._pi_trailing_newline_patched = true
    selection.chat_render = function(self, ...)
        local chat = self and self.Chat
        local before = (chat and type(chat.messages) == "table") and #chat.messages or 0
        local ret = orig_render(self, ...)
        if chat and type(chat.messages) == "table" and #chat.messages > before then
            local msg = chat.messages[#chat.messages]
            if type(msg) == "table" and type(msg.content) == "string" and not msg.content:match("\n\n$") then
                msg.content = msg.content:gsub("\n?$", "\n\n")
            end
        end
        return ret
    end
end

-- 既存セッション復元時に、閉じフェンスと同一行にくっついたテキスト（例: ````selection ...）
-- を改行で分離してコードブロックが正しく閉じるようにする。
local function patch_acp_restore_fences()
    local ok, render = pcall(require, "codecompanion.interactions.chat.acp.render")
    if not ok or render._pi_fence_fix_patched then
        return
    end
    local orig_restore = render.restore_session
    if type(orig_restore) ~= "function" then
        return
    end
    render._pi_fence_fix_patched = true
    render.restore_session = function(chat, updates, ...)
        local ret = orig_restore(chat, updates, ...)
        local bufnr = chat and chat.bufnr
        if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
            local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
            local fixed, changed = {}, false
            local in_fence_len = nil
            for _, line in ipairs(lines) do
                if not in_fence_len then
                    local ticks = line:match("^(`%`%`+)")
                    if ticks then
                        in_fence_len = #ticks
                    end
                    fixed[#fixed + 1] = line
                else
                    local ticks, rest = line:match("^(`%`%`+)(.*)$")
                    if ticks and #ticks >= in_fence_len then
                        in_fence_len = nil
                        if rest ~= "" and rest:match("%S") then
                            fixed[#fixed + 1] = ticks
                            fixed[#fixed + 1] = ""
                            fixed[#fixed + 1] = rest
                            changed = true
                        else
                            fixed[#fixed + 1] = line
                        end
                    else
                        fixed[#fixed + 1] = line
                    end
                end
            end
            if changed then
                local was_mod = vim.bo[bufnr].modifiable
                vim.bo[bufnr].modifiable = true
                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, fixed)
                vim.bo[bufnr].modifiable = was_mod
            end
        end
        return ret
    end
end

-- pi-acp は ACP の configOptions で未設定の description に JSON の null（vim.NIL）を返すため、
-- `/acp_session_options` の文字列連結でエラーになるのを防ぐために vim.NIL を除去する。
function M.setup()
    patch_selection_newline()
    patch_acp_restore_fences()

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
