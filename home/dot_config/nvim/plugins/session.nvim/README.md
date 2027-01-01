# session.nvim

`:mksession!` / `:source` をベースに、メタデータ sidecar（`.json`）・`workspace.nvim` 連携・追加データ／復元フック・一時バッファの安全なクリーンアップを備えた最小構成 Neovim セッションプラグインです（`rmagatti/auto-session` 代替）。

Lua モジュール名は `session` です。

- Windows パスを含むセッション名を可逆かつ Windows 安全なファイル名へエンコードします。
- 自動保存・自動復元は行わず、明示的な `:SessionSave` / `:SessionRestore`（または Lua API）のみで動作します。
- 復元前後に一時バッファ（デフォルトは `checkhealth` / `qf` / `help` および `terminal` / `prompt` / `quickfix` / `help` の `buftype`）を安全にクリーンアップし、必要に応じてカスタム判定や `before_restore` / `after_restore` フックを追加できます。

## インストール（lazy.nvim 例）

```lua
{
  dir = vim.fn.stdpath("config") .. "/plugins/session.nvim",
  cmd = { "SessionSave", "SessionRestore" },
  keys = {
    { "<leader>ss", "<cmd>SessionSave<CR>", desc = "Save Session" },
    { "<leader>sr", "<cmd>SessionRestore<CR>", desc = "Restore Session" },
    { "<leader>cr", "<cmd>SessionSave<CR><cmd>restart<CR>", desc = "Save Session and Restart" },
  },
  opts = {
    root_dir = (os.getenv("XDG_CACHE_HOME") or vim.fn.stdpath("cache")) .. "/nvim_sessions",
    suppressed_dirs = { "~/", "/Users", "/", "/home" },
    sessionoptions = "blank,buffers,curdir,help,tabpages,localoptions",
    transient_filetypes = { "netrw" },
  },
  config = function(_, opts)
    require("session").setup(opts)
  end,
}
```

## コマンド

| コマンド | 説明 |
| --- | --- |
| `:SessionSave [name]` | 現在のセッションを保存する（`name` 省略時は正規化済み `cwd` をキーに使用） |
| `:SessionRestore [name]` | 保存済みセッションを復元する（保存済みセッション名補完対応） |

## Lua API

```lua
local session = require("session")

session.setup(opts)      -- SessionConfig
session.save(name?)      -- -> boolean
session.restore(name?)   -- -> boolean
session.list()           -- -> string[]（保存済みセッション名一覧）
```

### オプション

- `root_dir`: セッション `.vim` とメタデータ `.json` の保存先ディレクトリ
- `suppressed_dirs`: 引数なし `save()` / `restore()` をスキップするディレクトリ一覧（デフォルト `{}`、`~/` 展開・末尾 `/*` プレフィックス対応）
- `sessionoptions`: 保存時のみ一時的に適用し保存後に元へ戻す `vim.o.sessionoptions`（デフォルト `nil`＝現在の設定をそのまま使用）
- `transient_filetypes`: デフォルト（`checkhealth`, `qf`, `help`）に追加・上書きする一時バッファ対象 `filetype` の配列またはマップ
- `transient_buftypes`: デフォルト（`terminal`, `prompt`, `quickfix`, `help`）に追加・上書きする一時バッファ対象 `buftype` の配列またはマップ
- `is_transient_buf`: `fun(bufnr: integer): boolean` — 追加の一時バッファ判定コールバック
- `before_restore`: `fun(session_name: string)` — セッション `:source` 前に実行されるフック
- `after_restore`: `fun(session_name: string)` — セッション `:source` 成功直後に実行されるフック
- `save_extra_data`: `fun(session_name: string): any` — sidecar `.json` の `extra` に保存する追加データを返すフック
- `restore_extra_data`: `fun(session_name: string, data: any)` — 復元時に `extra` を受け取るフック

## `workspace.nvim` 連携

`workspace.nvim` が利用可能な場合、保存時に `workspace.current().file` を sidecar `.json` の `workspace_file` に記録し、復元時に `workspace.load(file)` を自動で呼び出します。`workspace.nvim` が未導入でもエラーにはなりません。

## アーキテクチャ

`core/` は `integrations/` やエディタ・表示ヘルパーに一切依存しない純粋ロジック層です。

- `lua/session/core/model.lua`: パス正規化、Windows 安全なセッション名エンコード/デコード、メタデータモデル、抑制ディレクトリ判定
- `lua/session/integrations/workspace.lua`: `workspace.nvim` との任意連携
- `lua/session/store.lua`: `:mksession!` / `:source`、`.json` sidecar 読み書き、一時バッファクリーンアップ
- `lua/session/init.lua`: 公開ファサードおよび通知
- `plugin/session.lua`: `:SessionSave` / `:SessionRestore` ユーザーコマンド登録

## テスト

`session.nvim` ディレクトリで以下を実行します。

```sh
nvim --headless -u NONE --cmd "set rtp+=." -l tests/run.lua
```
