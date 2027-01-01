# startup.nvim

`goolord/alpha-nvim` の代替となる最小構成の Startify 風スタートアップダッシュボード Neovim プラグインです（Lua モジュール名: `startup`）。

- `core/` は `vim.api` やエディタ・表示ヘルパーに一切依存しない純粋ロジック
- `vim.v.oldfiles` から実在ファイルのみを `mru_cwd` / `mru_all` に重複なしで自動分類（Windows パス対応）
- Readonly scratch バッファ（`buftype=nofile`, `filetype=startup`, `modifiable=false`）を描画し、移動・実行・ショートカットキー割り当て用の公開 API を提供。ファイル・アクション実行時にクリーンに閉じてウィンドウ設定を復元

## インストール（lazy.nvim 例）

```lua
{
  dir = vim.fn.stdpath("config") .. "/plugins/startup.nvim",
  lazy = false,
  opts = {
    mru_limit = 5,
    auto_open = true,
    actions = {
      { key = "s", label = "Restore session", cmd = "SessionRestore" },
      { key = "e", label = "New file", cmd = "enew" },
      { key = "q", label = "Quit", cmd = "qa" },
    },
  },
  config = function(_, opts)
    local startup = require("startup")
    startup.setup(opts)
    vim.api.nvim_create_autocmd("FileType", {
      pattern = "startup",
      callback = function(ev)
        local km = { buffer = ev.buf, nowait = true, silent = true }
        vim.keymap.set("n", "j", function() startup.move_next(ev.buf) end, km)
        vim.keymap.set("n", "<Down>", function() startup.move_next(ev.buf) end, km)
        vim.keymap.set("n", "k", function() startup.move_prev(ev.buf) end, km)
        vim.keymap.set("n", "<Up>", function() startup.move_prev(ev.buf) end, km)
        vim.keymap.set("n", "gg", function() startup.move_first(ev.buf) end, km)
        vim.keymap.set("n", "G", function() startup.move_last(ev.buf) end, km)
        vim.keymap.set("n", "<CR>", function() startup.activate(ev.buf) end, km)
        startup.bind_item_keys(ev.buf)
      end,
    })
  end,
  keys = {
    { "<leader>a", "<cmd>Startup<CR>", desc = "Open startup page" },
  },
}
```

## コマンド

| コマンド | 説明 |
| --- | --- |
| `:Startup` | スタートアップダッシュボードを開く |

## キーマップ

プラグイン内ではキーマップをハードコードしません。`FileType startup` の autocmd から `startup.move_next` / `move_prev` / `move_first` / `move_last` / `activate` およびオプトインの `startup.bind_item_keys(buf)` を任意のキーに割り当てます。

## Lua API

```lua
local startup = require("startup")

startup.setup({
  header = nil,      -- string[]（省略時はデフォルトバナー）
  actions = {},      -- { key = string, label = string, action|cmd = string|function }[]（省略時は空）
  mru_limit = 5,     -- mru_cwd / mru_all それぞれの最大表示件数
  auto_open = true,  -- 引数なし・空の無名バッファ起動時に自動で開く
})

startup.open()             -- -> buf, model
startup.move_next(buf?)    -- 次のアイテム行へ移動
startup.move_prev(buf?)    -- 前のアイテム行へ移動
startup.move_first(buf?)   -- 先頭のアイテム行へ移動
startup.move_last(buf?)    -- 末尾のアイテム行へ移動
startup.activate(buf?)     -- カーソル行のアイテムを実行
startup.bind_item_keys(buf?) -- アクションおよび MRU のショートカットキーをバッファへ登録（オプトイン）
```

## アーキテクチャ

- `lua/startup/core/layout.lua`: ダッシュボードモデル（`lines` / `keymaps` / `highlights`）を構築する純粋ロジック
- `lua/startup/mru.lua`: `vim.v.oldfiles` の収集・Windows パス正規化・`mru_cwd` / `mru_all` 分類
- `lua/startup/buffer.lua`: scratch バッファ描画・ハイライト適用（`ColorScheme` 追従）・移動/実行/オプトインショートカット登録・クリーン終了とウィンドウオプション復元
- `lua/startup/init.lua`: 公開ファサード（`setup()` / `open()` / `move_*()` / `activate()` / `bind_item_keys()`）
- `plugin/startup.lua`: `:Startup` ユーザーコマンド登録

## テスト

`startup.nvim` ディレクトリで以下を実行します。

```sh
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua" -c "qa!"
```
