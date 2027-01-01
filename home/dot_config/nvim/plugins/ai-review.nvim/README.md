# ai-review.nvim

AI エージェントによるローカル変更を **複数リポジトリ横断** で把握・レビュー・編集・Undo するための Neovim プラグイン。

## 主な機能

- **複数リポジトリ対応 Git Shadow Snapshot**
  - 一時 `GIT_INDEX_FILE`（`<git-dir>/ai-review-index`）を使い、普段の `git status`・ステージング・`HEAD` を一切汚さずにスナップショットを記録します。
  - `workspace.nvim` が導入されている場合は `workspace.get_repos()` で全リポを自動対象にし、未導入時はカレントディレクトリの Git ルートにフォールバックします。
  - 参照形式：`refs/worktree/ai-review/snapshots/<id>` / `refs/worktree/ai-review/latest`
- **差分一覧 & `snacks.nvim` 連携**
  - 未追跡（untracked）ファイルを含む `A` / `M` / `D` と `+N -M` を集計します。
  - `snacks.nvim` の `Snacks.picker` で diff プレビュー付き一覧を開けます（未導入時は `vim.ui.select` にフォールバック）。
- **直接編集できる Side-by-Side Diff**
  - 左ペイン：ベース時点の読み取り専用スクラッチバッファ
  - 右ペイン：実ファイルバッファ（LSP・補完込みでそのまま手直し可能）
- **ファイル / リポ / ワークスペース単位の Undo**
  - 新規作成された未追跡ファイルの削除も含め、実 Git インデックスを触らずにベース時点へ復元します。
- **確認済みチェック (`[x]`) & 自動リフレッシュ**
  - `repo + path + content hash` 単位で確認済みを保持し、ファイル内容が変わると自動で未確認に戻ります。
  - `FocusGained` で `silent! checktime` と `User AiReviewUpdated` を発火します。

## インストール（`lazy.nvim`）

```lua
{
  dir = vim.fs.joinpath(vim.fn.stdpath("config"), "plugins", "ai-review.nvim"),
  name = "ai-review.nvim",
  opts = {
    auto_refresh = true, -- FocusGained での checktime & AiReviewUpdated
    diff_layout = "tab", -- "tab" または "split"
    picker_keys = {
      input = {
        ["u"] = { "undo_file", mode = { "n" }, desc = "Undo file" },
        ["<M-u>"] = { "undo_file", mode = { "n", "i" }, desc = "Undo file" },
        ["r"] = { "toggle_reviewed", mode = { "n" }, desc = "Toggle reviewed" },
        ["<M-r>"] = { "toggle_reviewed", mode = { "n", "i" }, desc = "Toggle reviewed" },
      },
      list = {
        ["u"] = { "undo_file", desc = "Undo file" },
        ["<M-u>"] = { "undo_file", desc = "Undo file" },
        ["r"] = { "toggle_reviewed", desc = "Toggle reviewed" },
        ["<M-r>"] = { "toggle_reviewed", desc = "Toggle reviewed" },
      },
    },
  },
}
```

## コマンド

| コマンド | 説明 |
| --- | --- |
| `:AiReview` | 変更一覧ピッカーを開く（`<CR>` Diff。`undo_file` / `toggle_reviewed` アクションは `opts.picker_keys` で任意のキーに割り当て可能） |
| `:AiReviewSnapshot [label]` | 対象リポ一斉に Shadow Snapshot を作成し、ベースに設定 |
| `:AiReviewSnapshots` | 比較ベースにするスナップショットまたは `HEAD` を選択 |
| `:AiReviewBaseHead` | 比較ベースを `HEAD` に切り替え |
| `:AiReviewUndoFile` | 現在バッファのファイルをベース時点へ Undo |
| `:AiReviewUndoAll[!]` | ワークスペース全体の変更を Undo（`!` で確認プロンプト省略） |
| `:AiReviewToggleReviewed` | 現在バッファの確認済み（`[x]`）をトグル |

## Lua API

```lua
local ai_review = require("ai_review")

ai_review.create_snapshot("before refactor")
ai_review.list_snapshots()
ai_review.set_base("HEAD") -- または snapshot id
ai_review.get_base()

local changes = ai_review.get_changes()
ai_review.open_diff(changes[1])
ai_review.toggle_reviewed(changes[1])
ai_review.clear_reviewed()

ai_review.undo_file(changes[1])
ai_review.undo_repo("/path/to/repo", { force = false })
ai_review.undo_all({ force = false })
```

## Pi 等の外部 AI エージェント連携（Phase 3）

`scripts/ai-review-snapshot.sh` を使うと、Neovim と完全に同じ `refs/worktree/ai-review/snapshots/<id>` 形式で外部プロセスからスナップショットを記録できます。

```bash
# カレントリポジトリをスナップショット
./scripts/ai-review-snapshot.sh --label "pi: turn start"

# 複数リポジトリを同じ ID で一斉スナップショット
./scripts/ai-review-snapshot.sh --label "pi: turn start" /path/to/repo1 /path/to/repo2

# *.code-workspace から対象リポジトリを読み込んでスナップショット
./scripts/ai-review-snapshot.sh --label "pi: turn start" --workspace /path/to/project.code-workspace
```

### Pi Extension フック例

Pi のターン開始フック（例：`agent_start` / `turn_start`）で実行すると、AI がファイルを書き換える直前の状態を自動保存でき、Neovim 側でそのまま `:AiReview` で差分レビュー・Undo できます。

```ts
// ~/.pi/agent/extensions/ai-review-snapshot.ts
import type { ExtensionAPI } from "@mariozechner/pi-coding-agent";
import { execFileSync } from "node:child_process";

const SNAPSHOT_SCRIPT = "/path/to/ai-review.nvim/scripts/ai-review-snapshot.sh";

export default function (pi: ExtensionAPI) {
  pi.on("agent_start", async (_event, ctx) => {
    try {
      execFileSync("bash", [SNAPSHOT_SCRIPT, "--label", "pi: agent_start", ctx.cwd], {
        stdio: "ignore",
      });
    } catch {
      // git 管理外のディレクトリ等では無視
    }
  });
}
```

## アーキテクチャ（レイヤー構成）

`core` 層は `integrations` やエディタ・UI モジュール（および `vim` グローバル）に一切依存しない純粋ロジックとして分離されています。

- `lua/ai_review/core/` — 純粋ロジック（`snapshot.lua`: ID/ref/ベース解決、`changes.lua`: diff パース/正規化/確認済み状態、`undo.lua`: Undo 計画計算）
- `lua/ai_review/integrations/` — 外部アダプタ（`git.lua`: 一時 `GIT_INDEX_FILE` による Git CLI、`workspace.lua`: `workspace.nvim` 連携、`snacks.lua`: `Snacks.picker` 連携）
- `lua/ai_review/picker.lua` / `lua/ai_review/diff.lua` — UI オーケストレーション（ピッカー制御・フォールバック・確認ダイアログ、Side-by-Side Diff 表示）
- `lua/ai_review/autocmds.lua` / `lua/ai_review/fs.lua` — Neovim 基盤（`WorkspaceChanged` / `FocusGained` `checktime` / `AiReviewUpdated`、ファイル I/O・バッファ再読込/削除）
- `lua/ai_review/init.lua` — 各層を結合する公開ファサード API

## テスト

```bash
nvim --headless -u NONE -l tests/run.lua
```
