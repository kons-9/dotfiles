-- Headless test suite for llm-ime.nvim
local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("PASS: " .. name)
    else
        failed = failed + 1
        print("FAIL: " .. name .. " -> " .. tostring(err))
    end
end

test("core/prompt works without integrations or editor/view helpers", function()
    local p = require("llm_ime.core.prompt")
    assert(package.loaded["llm_ime.integrations.copilot"] == nil, "core must not load integrations.copilot")
    assert(package.loaded["llm_ime.region"] == nil, "core must not load region")
    assert(type(p.get_prompt("ja")) == "string" and p.get_prompt("ja"):find("Japanese", 1, true))
    assert(type(p.get_prompt("en")) == "string" and p.get_prompt("en"):find("English", 1, true))
    assert(p.get_prompt("ja", { ja = "custom" }) == "custom")
    assert(p.normalize_output("hello\r\n\r\n") == "hello")
end)

test("convert replaces current line via mocked adapter", function()
    local llm_ime = require("llm_ime")
    llm_ime.setup({
        adapter = {
            complete = function(opts, cb)
                assert(opts.text == "tatoeba test")
                cb("例えばテスト\n", nil)
            end,
        },
    })
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "tatoeba test" })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    llm_ime.convert("ja")
    assert(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "例えばテスト")
end)

test("convert skips replace if buffer changed during async request", function()
    local llm_ime = require("llm_ime")
    local pending_cb
    llm_ime.setup({
        adapter = {
            complete = function(_, cb)
                pending_cb = cb
            end,
        },
    })
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "original" })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    llm_ime.convert("ja")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "edited" })
    pending_cb("converted", nil)
    assert(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "edited")
end)

test("convert still applies when cursor moves and lines are inserted above", function()
    local llm_ime = require("llm_ime")
    local pending_cb
    llm_ime.setup({
        adapter = {
            complete = function(_, cb)
                pending_cb = cb
            end,
        },
    })
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "line 1", "tatoeba target", "line 3" })
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    llm_ime.convert("ja")

    -- Move away and insert 2 lines above the target while conversion is in flight
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "inserted a", "inserted b" })

    pending_cb("例えばターゲット", nil)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert(lines[4] == "例えばターゲット", "expected shifted line 4 to be replaced, got: " .. vim.inspect(lines))
end)

test("setup keeps defaults immutable, does not deep-merge adapter, and removes M.prompts", function()
    local llm_ime = require("llm_ime")
    assert(llm_ime.prompts == nil, "unused M.prompts should be removed")

    local custom_adapter = {
        marker = "custom",
        complete = function(_, cb)
            cb("ok", nil)
        end,
    }
    llm_ime.setup({ model = "test-model", auth_path = "/tmp/auth.json", adapter = custom_adapter })
    assert(llm_ime.config.adapter == custom_adapter, "adapter must be assigned by reference, not deep-merged")
    assert(llm_ime.config.model == "test-model")
    assert(llm_ime.config.auth_path == "/tmp/auth.json")

    -- Re-calling setup() with empty opts resets back to immutable defaults
    llm_ime.setup({})
    assert(llm_ime.config.model == nil, "default model should be nil")
    assert(llm_ime.config.auth_path == nil)
    assert(llm_ime.config.adapter == require("llm_ime.integrations.copilot"))
end)

test(":LlmImeJa and :LlmImeEn forward Ex range to convert", function()
    vim.cmd("runtime plugin/llm_ime.lua")
    local llm_ime = require("llm_ime")
    local captured_text
    llm_ime.setup({
        adapter = {
            complete = function(opts, cb)
                captured_text = opts.text
                cb("LINE2_CONV\nLINE3_CONV", nil)
            end,
        },
    })
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "line 1", "line 2", "line 3", "line 4" })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd("2,3LlmImeJa")
    assert(captured_text == "line 2\nline 3", "expected range lines 2..3, got: " .. tostring(captured_text))
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert(lines[1] == "line 1" and lines[2] == "LINE2_CONV" and lines[3] == "LINE3_CONV" and lines[4] == "line 4")

    vim.cmd("4LlmImeEn")
    assert(captured_text == "line 4", "expected single Ex range line 4, got: " .. tostring(captured_text))
end)

test("region.capture('v') handles empty end line without out-of-range error and replace guards modifiable", function()
    local region = require("llm_ime.region")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "hello", "" })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd("normal! vj")
    local reg = region.capture("v")
    region.exit_visual("v")
    assert(reg.kind == "text" and reg.text == "hello\n", "expected visual selection ending on empty line, got: " .. vim.inspect(reg))

    -- Guard non-modifiable buffer in replace()
    vim.bo[buf].modifiable = false
    local ok, err = region.replace(reg, "replaced")
    assert(ok == false and type(err) == "string" and err:find("modifiable", 1, true), "expected modifiable guard error, got: " .. tostring(err))
end)

test("copilot.complete honors optional auth_path", function()
    local copilot = require("llm_ime.integrations.copilot")
    local missing = vim.fn.tempname() .. "_missing_auth.json"
    local got_err
    copilot.complete({
        model = "test",
        auth_path = missing,
        system_prompt = "sys",
        text = "hi",
    }, function(_, err)
        got_err = err
    end)
    assert(type(got_err) == "string" and got_err:find(missing, 1, true), "expected error mentioning custom auth_path, got: " .. tostring(got_err))
end)

print(string.format("Summary: %d passed, %d failed", passed, failed))
if failed > 0 then
    vim.cmd("cquit 1")
end
