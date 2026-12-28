# dotfiles

[chezmoi](https://www.chezmoi.io/) + [mise](https://mise.jdx.dev/) ベースのクロスプラットフォーム（Linux / Windows）dotfiles です。

## 構成

- `home/` — chezmoi のソースルート（`.chezmoiroot` で指定）。標準の `~/.config` を使用
  - `dot_config/mise/config.toml` — CLI・言語ランタイム定義
  - `dot_config/{nvim,zsh,tmux,wezterm,alacritty,git,Code,kanata,python}` — 各種設定
  - `AppData/`, `wezterm.ahk` — Windows 専用設定（`.chezmoiignore` で OS 別に制御）
- `initialize/` — OS 別の最小パッケージ + `chezmoi` / `mise` 導入スクリプト
- `minimal/` — 最小限の bash / vim 環境
- `test/` — Docker による配置検証

## セットアップ

### Linux (Arch / Ubuntu / Fedora)

```bash
bash initialize/linux.sh
make init
```

### Windows (PowerShell)

```powershell
.\initialize\windows.ps1
chezmoi init --source . --apply
mise install
```

### デスクトップの常駐起動

- Windows は初期化時にユーザーのスタートアップへ `Dotfiles Desktop` を登録します。`chezmoi apply` 後、次回ログインから Kanata、GlazeWM、Tacky Borders、ポインターを起動します。既に動作中のプロセスは重複起動しません。ログは `%LOCALAPPDATA%\dotfiles-desktop\startup.log` に保存します。
- Linux は Sway セッション開始時に Kanata を起動します。ログイン画面で Sway を選択してください。Linux の枠表示は Sway の標準機能を使います。GlazeWM と Tacky Borders は Windows 用です。
- Linux の初期化は Sway、Wofi、Alacritty と、リポジトリにあれば Kanata を導入します。`make init` では Kanata が見つからない場合に mise の Rust でビルドします。入力デバイスの権限設定は [Kanata の Linux 手順](https://github.com/jtroo/kanata/blob/main/docs/setup-linux.md) を参照してください。入力デバイスへの権限付与にはキー入力を読み取れるリスクがあります。

Windows で常駐を今すぐ開始する場合は `& "$HOME/.config/desktop/start-windows.ps1"` を実行します。

## テスト

```bash
make test
```

