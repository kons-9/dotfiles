# term.nvim

`akinsho/toggleterm.nvim` を置き換えるための最小構成 Neovim ターミナルプラグインです（Lua モジュール名: `term`）。

- 下部スプリット（`botright split`）と中央フロートの両レイアウトに対応。
- ウィンドウを閉じても生存中のターミナルバッファを保持し、再オープン時に再利用します（プロセス終了済みの場合は新規起動）。
- 複数の管理対象ターミナルを一括で閉じ・直前のターミナルを再オープンできる `toggle_all()` を提供します。

## インストール（lazy.nvim 例）

```lua
{
  dir = vim.fn.stdpath("config") .. "/plugins/term.nvim",
  cmd = { "TermToggle", "TermToggleAll", "TermFloat" },
  keys = {
    { "<leader><C-t>", "<cmd>TermToggle 20<CR>", mode = "n", desc = "Toggle terminal" },
    { "<C-t>", "<C-\\><C-n><cmd>TermToggleAll<CR>", mode = "t", desc = "Toggle all terminals" },
  },
  opts = {
    height = 20,
    -- shell = vim.o.shell,
    float_border = "rounded",
  },
  config = function(_, opts)
    require("term").setup(opts)
  end,
}
```

## コマンド

| コマンド | 説明 |
| --- | --- |
| `:TermToggle [size]` | 下部スプリットターミナルをトグル（`size` で高さ指定可） |
| `:TermToggleAll` | 管理中のターミナルウィンドウが開いていればすべて閉じ、閉じていれば最後に使ったターミナルを再オープン |
| `:TermFloat [cmd]` | 中央フロートターミナルをトグル（`cmd` 指定時はそのコマンドを起動） |

## Lua API

```lua
local term = require("term")

term.setup({
  height = 20,             -- スプリット時のデフォルト高さ
  shell = nil,             -- 省略時は vim.o.shell
  float_border = "rounded", -- フロートウィンドウの枠線スタイル
})

term.toggle({
  id = 1,                  -- 省略可（split は 1、float は "float"）
  size = 20,               -- 省略可（高さ）
  layout = "split",        -- "split" | "float"
  cmd = nil,               -- 起動コマンド（省略時は shell / vim.o.shell）
})

term.toggle_all()          -- 全ターミナルウィンドウを閉じる / 直前のターミナルを再オープン
term.close_all()           -- 開いている管理対象ターミナルウィンドウをすべて閉じる
```

## アーキテクチャ

`core/` を最下層とし、`core/` からエディタヘルパーやファサード層への依存を持たない構成です。

- `lua/term/core/state.lua`: ターミナル登録モデル（`{ id, name, bufnr, height, layout }` の追加・検索・削除・一覧・最終アクティブ管理、純粋ロジック）
- `lua/term/window.lua`: スプリット / 中央フロートの開閉、`termopen` によるジョブ起動、`startinsert`、バッファ / ジョブ生存確認
- `lua/term/init.lua`: 公開ファサード（`setup` / `toggle` / `toggle_all` / `close_all`）
- `plugin/term.lua`: ユーザーコマンド定義

## テスト

`term.nvim` ディレクトリで以下を実行します。

```sh
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua" -c "qa!"
```
