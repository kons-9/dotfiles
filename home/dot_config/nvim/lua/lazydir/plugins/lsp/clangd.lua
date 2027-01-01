return {
    root_dir = function(bufnr, on_dir)
        -- 共通の親に統合した compile_commands.json があれば、下位の .clangd などより優先し、
        -- 複数の作業リポジトリを同じ clangd で扱う。DB が複数あれば、開いたファイルに最も近いものを使う。
        -- 親に DB がなければ、下のマーカーはすべて同じ優先度で、最も近いものを使う。
        local root = vim.fs.root(bufnr, {
            "compile_commands.json",
            { ".clangd", ".clang-tidy", ".clang-format", "compile_flags.txt" },
        })
        if root then
            on_dir(root)
        end
    end,
    cmd = function(dispatchers, config)
        local root = config.root_dir
        -- .idx に含まれない作業リポジトリの参照を追うため、.idx があっても有効にする。
        local cmd = { "clangd", "--background-index=true" }
        if root then
            local compile_commands_path = root .. "/compile_commands.json"
            local index_path = root .. "/.cache/project.idx"

            -- バックグラウンドインデックスは、この DB に登録した翻訳単位を起点にする。
            -- 依存側を .idx だけで扱うなら、依存側の翻訳単位はこの DB に含めない。
            if vim.uv.fs_stat(compile_commands_path) then
                table.insert(cmd, "--compile-commands-dir=" .. root)
            end
            -- .idx は固定した依存ソース用。生成時と同じ版・パスのソースと組み合わせる。
            -- バックグラウンドインデックスは .idx を更新しない。
            if vim.uv.fs_stat(index_path) then
                table.insert(cmd, "--index-file=" .. index_path)
            end
        end
        return vim.lsp.rpc.start(cmd, dispatchers, { cwd = config.cmd_cwd or root })
    end,
    init_options = {
        clangdFileStatus = true,
    },
}
