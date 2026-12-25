# dotfiles

[chezmoi](https://www.chezmoi.io/) + [mise](https://mise.jdx.dev/) ベースのクロスプラットフォーム（Linux / Windows）dotfiles です。

## 構成

- `home/` — chezmoi のソースルート（`.chezmoiroot` で指定）。標準の `~/.config` を使用
  - `dot_config/mise/config.toml` — CLI・言語ランタイム定義
  - `dot_config/{nvim,zsh,tmux,wezterm,alacritty,git,Code,xremap,systemd,python}` — 各種設定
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

xremap を有効化する場合（任意）:

```bash
make xremap
```

### Windows (PowerShell)

```powershell
.\initialize\windows.ps1
chezmoi init --source . --apply
mise install
```

## テスト

```bash
make test
```

