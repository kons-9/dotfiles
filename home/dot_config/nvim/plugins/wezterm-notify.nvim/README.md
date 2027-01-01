# wezterm-notify.nvim

Neovim から WezTerm のデスクトップ通知を送る小さなプラグインです。
`vim.notify` を置き換えず、必要な箇所から明示的に呼び出します。

```lua
require("wezterm_notify").show("応答が完了しました", "Neovim")
```

タイトルを省略すると `Neovim` になります。コマンドからも試せます。

```vim
:WezTermNotify 通知テスト
```

WezTerm で動く Neovim 0.12 以降の内蔵 TUI では OSC 777 を送ります。
WezTerm 以外、tmux 内、GUI のみ、headless、または `nvim_ui_send` がない環境では
`vim.notify` にフォールバックします。デスクトップ通知の表示は WezTerm と OS の通知設定に従います。

## テスト

プラグインディレクトリで実行します。

```sh
nvim --headless -u NONE -c "set rtp+=." -l tests/run.lua
```
