-- Public facade for llm-ime.nvim.
local prompt = require("llm_ime.core.prompt")
local copilot = require("llm_ime.integrations.copilot")
local region_mod = require("llm_ime.region")

local M = {}

local status_ns = vim.api.nvim_create_namespace("llm_ime")

local function show_pending(bufnr, row, lang)
    return vim.api.nvim_buf_set_extmark(bufnr, status_ns, row, 0, {
        virt_text = { { " [converting -> " .. lang .. "...]", "Comment" } },
        virt_text_pos = "eol",
    })
end

local function clear_pending(bufnr, mark_id)
    if mark_id and bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.api.nvim_buf_del_extmark, bufnr, status_ns, mark_id)
    end
end

local function notify(msg, level)
    vim.notify("llm_ime: " .. msg, level or vim.log.levels.INFO)
end

local DEFAULT_CONFIG = {
    model = nil,
    timeout_sec = 15,
    auth_path = nil,
    adapter = copilot,
    prompts = nil,
}

local function make_config(opts)
    local cfg = {
        model = DEFAULT_CONFIG.model,
        timeout_sec = DEFAULT_CONFIG.timeout_sec,
        auth_path = DEFAULT_CONFIG.auth_path,
        adapter = DEFAULT_CONFIG.adapter,
        prompts = nil,
    }
    if type(opts) == "table" then
        if opts.model ~= nil then
            cfg.model = opts.model
        end
        if opts.timeout_sec ~= nil then
            cfg.timeout_sec = opts.timeout_sec
        end
        if opts.auth_path ~= nil then
            cfg.auth_path = opts.auth_path
        end
        if opts.adapter ~= nil then
            cfg.adapter = opts.adapter
        end
        if type(opts.prompts) == "table" then
            cfg.prompts = vim.deepcopy(opts.prompts)
        end
    end
    return cfg
end

M.config = make_config()

function M.setup(opts)
    M.config = make_config(opts)
end

function M._request_convert(text, lang, cb)
    local system_prompt = prompt.get_prompt(lang, M.config.prompts)
    if not system_prompt then
        return cb(nil, "unknown target language: " .. tostring(lang))
    end
    M.config.adapter.complete({
        model = M.config.model,
        timeout_sec = M.config.timeout_sec,
        auth_path = M.config.auth_path,
        system_prompt = system_prompt,
        text = text,
    }, function(raw, err)
        if err then
            return cb(nil, err)
        end
        cb(prompt.normalize_output(raw), nil)
    end)
end

function M.convert(lang, range)
    local mode = vim.api.nvim_get_mode().mode
    local reg = region_mod.capture(mode, range)
    if not range then
        region_mod.exit_visual(mode)
    end

    if vim.trim(reg.text) == "" then
        region_mod.release(reg)
        return
    end

    local mark_id = show_pending(reg.bufnr, reg.s_row, lang)
    M._request_convert(reg.text, lang, function(result, err)
        clear_pending(reg.bufnr, mark_id)
        if err then
            region_mod.release(reg)
            notify(err, vim.log.levels.ERROR)
            return
        end
        local ok, rerr = region_mod.replace(reg, result)
        if not ok and rerr then
            notify(rerr, vim.log.levels.WARN)
        end
    end)
end

return M
