if vim.g.loaded_llm_ime then
    return
end
vim.g.loaded_llm_ime = 1

vim.api.nvim_create_user_command("LlmImeJa", function(cmd_opts)
    local range = cmd_opts.range > 0 and { line1 = cmd_opts.line1, line2 = cmd_opts.line2 } or nil
    require("llm_ime").convert("ja", range)
end, { range = true, desc = "Convert line/selection to Japanese" })

vim.api.nvim_create_user_command("LlmImeEn", function(cmd_opts)
    local range = cmd_opts.range > 0 and { line1 = cmd_opts.line1, line2 = cmd_opts.line2 } or nil
    require("llm_ime").convert("en", range)
end, { range = true, desc = "Convert line/selection to English" })
