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
Kanata の開始・終了時刻と終了コードは `%LOCALAPPDATA%\dotfiles-desktop\Kanata.lifecycle.log` に記録されます。監視経由で起動した Kanata の終了コード `42` は緊急終了（左 Ctrl+Space+Esc）です。起動ごとの標準出力・標準エラーも同じディレクトリに保存します。終了後の自動再起動は行いません。

## Neovim / AgentChat

通常のチャット UI はローカルプラグイン [AgentChat](home/dot_config/nvim/plugins/agent-chat.nvim/README.md) にあります。キーバインドは [Neovim 側の設定](home/dot_config/nvim/lua/keymapping/agent_chat.lua) で管理します。

## Neovim / CodeCompanion（旧構成）

旧構成の CodeCompanion はキーバインドを持たず、Ex コマンドから明示的に起動します。チャットは `:CodeCompanionChat`（範囲選択して実行すると選択範囲を添えられます）で開き、アクション一覧は `:CodeCompanionActions` で開いて `Enter` で選択します。以下のアクションは下書きとして開くので、内容を確認してから `Ctrl+s` で送信してください。

- **PR Review**: 一覧、またはチャットの `/pr-review` から選べます。`gh` と GitHub 認証が必要です。別の PR を見る場合は、送信前に PR 番号か URL を追記してください。結果はチャットに返し、GitHub には投稿しないように指示します。
- **Web Search**: 検索語を追記して送信します。このアクションだけ Copilot HTTP（GitHub Copilot の認証が必要）と組み込みの DuckDuckGo 検索を使います。検索語は外部サービスに送られるため、機密情報は入力しないでください。
- **Delegate Read-only Task (Copilot CLI)**: Copilot CLI の ACP チャットを開いて、サブエージェントに調査を依頼します。Copilot CLI のインストールと認証が必要です。この操作で Pi にサブエージェントが追加されるわけではありません。既定のチャットは引き続き Pi です。

YAML Tree-sitter パーサーがない場合は、警告を出さずに CodeCompanion の組み込み Markdown プロンプトと Skills を非表示にします。必要なら `:TSInstall yaml` を実行して Neovim を再起動してください。上記のアクションと Pi 側の Skills は YAML パーサーがなくても使えます。

### Pi の拡張（任意）

Pi 側で PR レビュー、サブエージェント、Web 検索を使う場合は、配布元を確認してから次を実行します。`chezmoi apply` では外部パッケージを自動インストールしません。

```bash
pi install npm:@diegopetrucci/pi-review@0.1.21
pi install npm:pi-subagents@0.91.0
pi install npm:pi-web-search@2.0.0
```

Pi の端末では `/review pr 123` のように実行します。CodeCompanion では Pi のコマンドの補完は `/` ではなく `\` です。新しい Pi チャットで一度メッセージを送信して ACP セッションを開始すると、`\review pr 123` や `\run scout Hello, world! とだけ返してください。` が使えます。`\subagents` は実行ではなく管理用です。実行結果にモデル情報がある場合は、CodeCompanion のチャット内に `Subagent: scout · github-copilot/gpt-6.2-sol:low` のように表示します。

## WezTerm ヘッダー

上部の右側に項目を追加するには、次の dotfiles 管理外のパスに Lua ファイルを置きます。ファイルがなければ何も追加しません。

- Windows: `%LOCALAPPDATA%\wezterm\local\status.lua`
- その他: `$XDG_CONFIG_HOME/wezterm-local/status.lua`（未設定なら `~/.config/wezterm-local/status.lua`）

ファイルはセットアップ関数を返します。WezTerm は設定を読み込むごとにその関数を一度呼び、表示用の `register` と `set` を渡します。

```lua
return function(status)
    status.register('mode', function(window, pane)
        return window:active_key_table(), '#edc77a'
    end)
    status.set('example', 'Ready', '#80c997')
end
```

`register` の関数は表示更新時に呼ばれ、文字列と任意の前景色を返します。`nil` または空文字は非表示です。時間のかかる処理はローカル側でキャッシュするか、イベントハンドラから `set` で表示値を渡してください。共通設定はデータの取得先・形式・更新方法を知りません。

対応シェル（Windows の既定 PowerShell とこのリポジトリの zsh 設定）で `ssh` を実行すると、接続コマンドの実行中だけペインのタブ名に色付きの `ssh:` が付きます。手動タブ名を設定しても接頭辞は残ります。タブ名はアクティブペインに従い、接続先ホスト名やリモートの作業ディレクトリは自動検出しません。

## テスト

```bash
make test
```

