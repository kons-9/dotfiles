# os-wrapper.nvim

自作 Neovim プラグイン群で共有する OS・低レベルインフラ（パス・環境・ファイル I/O・外部プロセス実行）をまとめた基盤プラグイン。

## 構成

- `lua/os_wrapper/core/path.lua`: 純粋パス処理（`normalize`, `key`, `join`, `dirname`, `basename`, `is_abs`, `strip_crlf`, `shorten_home`）
- `lua/os_wrapper/env.lua`: OS 判定・標準ディレクトリ取得
- `lua/os_wrapper/fs.lua`: ファイル・JSON の読み書き、ディレクトリ作成・削除・コピー
- `lua/os_wrapper/proc.lua`: `vim.system` の同期／非同期ラッパー（CRLF 吸収付き）
- `lua/os_wrapper/init.lua`: 公開ファサード（`os_wrapper.path` / `.env` / `.fs` / `.proc`）
