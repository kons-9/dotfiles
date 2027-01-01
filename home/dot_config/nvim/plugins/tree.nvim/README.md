# tree.nvim

`oil.nvim` スタイルの ID ベース編集モデルと、展開・折りたたみ可能なツリービューを組み合わせた最小構成 Neovim ファイラプラグインです。

Lua モジュール名は `tree` です。

- 各行の先頭に不可視（`conceal`）な `/001 ` ID プレフィックスを付与し、通常の Vim 編集操作（`yy` / `dd` / `p` / `cw` / `o` / `%s`）と `:w` でファイルの作成・リネーム・移動・コピー・削除を一括適用します。
- 貼り付けた行の古いインデントや罫線文字は無視し、**直前の行**（展開中ディレクトリ `▾` なら子、折りたたみディレクトリ `▸` またはファイルなら同階層の兄弟）から配置先を自動決定して即座にツリー罫線を再整形します。
- `workspace.nvim` が読み込まれている場合はマルチルートのワークスペースフォルダ一覧を自動で表示します。
- ルート・フォルダ名・罫線・開閉マーカーを色分けします。`nvim-web-devicons` と Nerd Font があれば、ツリー罫線の先に開閉状態やファイル種別に応じたアイコンを表示し、フォルダの `▾` / `▸` は画面上では隠します。アイコンは表示専用で、編集・ヤンク・保存の対象にはなりません。アイコンがない場合は `▾` / `▸` をそのまま表示します。
- プラグイン内にグローバルおよびバッファローカルのキーマップはハードコードしません（`FileType tree` の autocmd から公開 API を割り当てます）。

## インストール（lazy.nvim 例）

```lua
{
  dir = vim.fn.stdpath("config") .. "/plugins/tree.nvim",
  dependencies = { "nvim-tree/nvim-web-devicons" }, -- アイコンが不要なら省略可
  cmd = { "Tree", "TreeToggle" },
  keys = {
    { "<leader>e", "<cmd>TreeToggle<CR>", desc = "Toggle Tree" },
  },
  opts = {
    show_hidden = false,
    confirm = true,
    open_cmd = nil, -- 例: "leftabove 35vsplit"
  },
  config = function(_, opts)
    local tree = require("tree")
    tree.setup(opts)
    vim.api.nvim_create_autocmd("FileType", {
      pattern = "tree",
      callback = function(ev)
        local km = { buffer = ev.buf, silent = true, nowait = true }
        vim.keymap.set("n", "<CR>", tree.enter, km)
        vim.keymap.set("n", "-", tree.parent, km)
        vim.keymap.set("n", "<C-l>", tree.refresh, km)
        vim.keymap.set("n", "q", tree.close, km)
        vim.keymap.set("n", "p", tree.paste, km)
        vim.keymap.set("n", "g.", tree.toggle_hidden, { buffer = ev.buf, silent = true })
        vim.keymap.set("n", "gx", tree.open_external, { buffer = ev.buf, silent = true })
      end,
    })
  end,
}
```

## コマンド

| コマンド | 説明 |
| --- | --- |
| `:Tree [dir]` | ツリーバッファを開く（`dir` 省略時は `workspace.nvim` または `cwd`） |
| `:TreeToggle [dir]` | ツリーバッファの開閉を切り替える |

## ツリーバッファ内のキー操作（dotfiles 割り当て例）

プラグイン本体ではキーマップを定義せず、`FileType tree` の autocmd で以下を割り当てます。

| キー | 公開関数 | 動作 |
| --- | --- | --- |
| `<CR>` | `tree.enter()` | ディレクトリなら展開/折りたたみ（`▸` / `▾`）、ファイルなら開く |
| `-` | `tree.parent()` | 単一ルート時は親ディレクトリへ移動（マルチルート時はワークスペース先頭を維持） |
| `p` | `tree.paste()` | 行単位の貼り付け。フォルダ行の上では中に貼り付ける（閉じていれば展開） |
| `<C-l>` | `tree.refresh()` | ディスクから再読み込み |
| `q` | `tree.close()` | ツリーウィンドウを閉じる |
| `g.` | `tree.toggle_hidden()` | ドットファイルと Git の無視対象の表示を切り替え |
| `gx` | `tree.open_external()` | カーソル行を OS の既定アプリで開く |
| `:w` | （`BufWriteCmd`） | 差分プランを確認プロンプト付きで実行し、ツリーを再描画 |

ファイルやフォルダを移動するには、移動元の行を `dd` で切り取り、移動先フォルダの行で `p`、最後に `:w` で反映します。フォルダを丸ごと移動するときは、移動元を折りたたんでから `dd` してください。

## Lua API

```lua
local tree = require("tree")

tree.setup(opts)     -- { show_hidden?, confirm?, open_cmd? }
tree.open(dir?)      -- -> buf, win
tree.toggle(dir?)
tree.enter()         -- ファイルを開く / ディレクトリを展開・折りたたみ
tree.parent()        -- 親ディレクトリ（またはワークスペース先頭）へ移動
tree.refresh()       -- 未保存編集を破棄してディスクから再読み込み
tree.close()         -- ツリーウィンドウを閉じる
tree.paste()         -- 行単位の貼り付け（折りたたみフォルダ行上では展開して中へ）
tree.toggle_hidden() -- ドットファイルと Git の無視対象の表示を切り替える
tree.open_external() -- カーソル行のファイル・フォルダを OS の既定アプリで開く
```

この dotfiles では、ツリーバッファ内で `g.` を押すと、ドットで始まる名前と `.gitignore` などで Git が無視する項目をまとめて表示・非表示にします。未保存の編集がある場合は切り替えません。`gx` は、カーソル行のファイルを既定アプリで、フォルダをファイルマネージャで開きます。

## アーキテクチャ

`core/` は `vim.*` およびツリー描画・罫線文字に一切依存しない純粋な ID ベースファイル操作バックエンドです。

- `lua/tree/core/path.lua`: パス正規化・キー生成・結合・`dirname` / `basename`（純粋ロジック）
- `lua/tree/core/registry.lua`: ゼロ埋め ID レジストリ（`001`, `002`, ...）
- `lua/tree/core/planner.lua`: 差分プランナ（作成・移動・コピー・削除・親子同時リネーム・スワップ循環・競合/自己内包検出）
- `lua/tree/integrations/fs.lua`: `os-wrapper.nvim`（未導入時は `vim.uv` フォールバック）による FS 操作およびリネーム時の開いているバッファ名追従
- `lua/tree/integrations/workspace.lua`: `workspace.nvim` との任意連携
- `lua/tree/renderer.lua`: ツリー描画・パース・直前行ベースの配置解決・リアルタイム罫線再整形
- `lua/tree/buffer.lua`: 編集可能スクラッチバッファ、`conceal`、`TextChanged` / `BufWriteCmd` および操作アクション
- `lua/tree/init.lua`: 公開ファサード
- `plugin/tree.lua`: `:Tree` / `:TreeToggle` ユーザーコマンド登録

## テスト

`tree.nvim` ディレクトリで以下を実行します。

```sh
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua" -c "qa!"
```
