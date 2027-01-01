# workspace.nvim

VS Code の `*.code-workspace` ファイルを読み込み・切り替えて、複数リポジトリ / フォルダを 1 つの作業空間として扱うための最小構成 Neovim プラグインです。

- サブディレクトリの `.git` 自動スキャンは行いません（明示的に読み込んだ `*.code-workspace` のみ対象、未読み込み時は `cwd` にフォールバック）。
- Telescope / oil.nvim / snacks.nvim などのキーマップや設定を自動でフック・上書きしません。シンプルな Lua API と `User` autocmd（`WorkspaceChanged`）のみ提供します。
- JSONC（`//`・`/* */` コメント、末尾カンマ）対応、Windows パス対応。

## インストール（lazy.nvim 例）

```lua
{
  dir = vim.fn.stdpath("config") .. "/plugins/workspace.nvim",
  opts = {
    -- 省略可: デフォルトは stdpath("state") .. "/workspace_nvim_recent.json"
    -- recent_file = vim.fn.stdpath("state") .. "/workspace_nvim_recent.json",
  },
}
```

## コマンド

| コマンド | 説明 |
| --- | --- |
| `:WorkspaceLoad <path>` | 指定した `*.code-workspace` を読み込む（ファイル補完対応） |
| `:WorkspaceClear` | 現在のワークスペースを解除する |
| `:WorkspaceInfo` | 現在のワークスペース概要を通知表示する |
| `:WorkspaceSelect` | 最近使ったファイルと `cwd` 直下の `*.code-workspace` から選択して読み込む |

## Lua API

```lua
local ws = require("workspace")

ws.setup(opts)          -- { recent_file?: string, max_recent?: integer }
ws.load(file_path)      -- -> State|nil, err?
ws.clear()              -- ワークスペース解除
ws.current()            -- -> State|nil
ws.get_folders()        -- -> Folder[]（未読み込み時は cwd の単一要素）
ws.get_repos()          -- -> Folder[]（git_root が non-nil なものを git_root 単位で重複排除）
ws.get_paths()          -- -> string[]（各フォルダの正規化済みパス配列）
ws.select()             -- vim.ui.select で選択して load()
ws.info()               -- 概要を通知表示
```

### 型

- `Folder`: `{ name = string, path = string, git_root = string|nil }`
- `State`: `{ file = string|nil, name = string|nil, folders = Folder[] }`

## イベント・他プラグイン連携

`load()` / `clear()` 実行時に `User` autocmd `WorkspaceChanged` が発火します（`ev.data` に `State|nil`）。

```lua
vim.api.nvim_create_autocmd("User", {
  pattern = "WorkspaceChanged",
  callback = function(ev)
    local state = ev.data -- WorkspaceState|nil
    if state then
      vim.notify("Switched workspace: " .. state.name)
    end
  end,
})

-- Telescope / snacks.nvim 等へフォルダ一覧を渡す例
local paths = require("workspace").get_paths()
```

## アーキテクチャ（レイヤ構成）

`core/` を最下層とし、`core/` から `integrations/` やエディタ・UI ヘルパーへの依存を持たない構成になっています。

- `lua/workspace/core/`
  - `jsonc.lua`: BOM / コメント / 末尾カンマ除去と JSON デコード（純粋ロジック）
  - `model.lua`: パス正規化・相対解決・状態構築・リポジトリ重複排除（純粋ロジック）
- `lua/workspace/integrations/`
  - `git.lua`: Git ルート検出インテグレーション（VCS 検出を差し替え可能に分離）
- `lua/workspace/selector.lua`: `:WorkspaceSelect` の `vim.ui.select` UI と `info()` の整形・表示
- `lua/workspace/storage.lua`: 最近使ったワークスペース永続化（`stdpath("state")`）とファイル読込
- `lua/workspace/init.lua`: 各モジュールを接続する公開ファサードおよび `WorkspaceChanged` autocmd 発火

## テスト

`workspace.nvim` ディレクトリで以下を実行します。

```sh
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua" -c "qa!"
```
