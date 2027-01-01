# llm-ime.nvim

半角ローマ字・ひらがな・英語の現在行／選択範囲を軽量 LLM で自然な日本語または英語へ変換する Neovim プラグイン。

## 層構造

- `lua/llm_ime/core/`: プロンプト定義・出力正規化（純粋ロジック）
- `lua/llm_ime/integrations/`: LLM 接続（標準は `~/.pi/agent/auth.json` 経由の GitHub Copilot API）
- `lua/llm_ime/region.lua`: Normal/Visual 範囲取得・安全置換
- `lua/llm_ime/init.lua`: 公開ファサード（変換中インジケーター・通知含む）

## コマンド

- `:LlmImeJa` — 現在行／選択範囲を日本語へ変換
- `:LlmImeEn` — 現在行／選択範囲を英語へ変換
