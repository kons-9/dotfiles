# pr-review.nvim

GitHub Pull Request を `git worktree` で detached 展開し、作業中のブランチを汚さずに **read-only 前提** でレビューするための Neovim プラグインです。

## 特徴

- **安全な worktree 展開**: `pull/<number>/head` をキャッシュ配下に detached `git worktree` 展開（既存 worktree は再利用）
- **デフォルト read-only**: worktree 内のファイルは自動的に `readonly = true` / `modifiable = false` を適用（必要時のみ `:PrReviewToggleReadonly` で切替可能）
- **サイドバイサイド Diff**: 左側に `git show <base>:<path>`（read-only）、右側に worktree ファイルを表示
- **Picker 連携**: `snacks.nvim` (`Snacks.picker`) があれば優先利用し、未導入時は `vim.ui.select` にフォールバック
- **複数リポジトリ対応**: `workspace.nvim` が読み込まれていれば `workspace.get_repos()` の全リポジトリから PR 一覧を取得（未導入時は現在の git root を使用）

## 動作要件

- Neovim 0.10+
- `git`
- `gh` (GitHub CLI、認証済み)
- 任意: `snacks.nvim`, `workspace.nvim`

## インストール（lazy.nvim）

```lua
{
  dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "pr-review.nvim"),
  opts = {
    readonly = true,
    -- worktree_root = vim.fs.joinpath(vim.fn.stdpath("cache"), "pr-review-worktrees"),
    -- remote = "origin",
    -- picker = "auto", -- "auto" | "snacks" | "select"
  },
}
```

## コマンド

| コマンド | 説明 |
| --- | --- |
| `:PrReview [pr_number_or_url]` | PR を worktree 展開し、変更ファイル一覧を開く（引数省略時は現在ブランチの PR） |
| `:PrReviewList` | workspace 内の全リポジトリ（または現在リポジトリ）の open PR 一覧から選択して展開 |
| `:PrReviewFiles` | アクティブな PR レビューの変更ファイル一覧を再度開く |
| `:PrReviewCleanup [worktree_path]` | アクティブな（または指定した）レビュー用 worktree を削除 |
| `:PrReviewToggleReadonly` | アクティブな PR レビュー worktree の read-only 保護をトグル |
| `:PrReviewComment [body]` | アクティブな PR に `gh pr comment` でコメントを投稿 |

## Lua API

```lua
local pr_review = require("pr_review")

pr_review.setup({ readonly = true })
pr_review.open(123)             -- PR 展開 + 変更ファイル picker
pr_review.list()                -- open PR 一覧
pr_review.files()               -- 変更ファイル picker 再表示
pr_review.open_diff(entry)      -- 左右 Diff 表示
pr_review.comment("LGTM!")      -- gh pr comment でコメント投稿
pr_review.toggle_readonly()     -- read-only トグル
pr_review.cleanup()             -- worktree 削除
pr_review.current()             -- アクティブなレビューセッション取得
```

## レイヤー構成

`core/` は `integrations/` やエディタ・UI モジュールに依存しない純粋な層として分離しています。

- `lua/pr_review/core/` (`pr.lua`, `diff.lua`): PR メタデータ正規化・base 候補構築・worktree パス計算・セッション状態・`git diff` パーサ
- `lua/pr_review/integrations/` (`git.lua`, `gh.lua`, `workspace.lua`, `snacks.lua`): `git` / `gh` CLI、`workspace.nvim`、`snacks.nvim` 連携
- `lua/pr_review/picker.lua`: Picker オーケストレーション
- `lua/pr_review/diff.lua`: サイドバイサイド Diff UI
- `lua/pr_review/readonly.lua`: バッファ単位および autocmd による read-only 保護とトグル
- `lua/pr_review/init.lua`: 公開 API を提供する薄いファサード

## テスト

GitHub へのネットワークアクセス不要でローカルの一時リポジトリを使って検証できます。

```bash
nvim --headless -u NONE -l tests/run.lua
```
