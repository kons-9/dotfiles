# AgentChat

Neovim 用チャット UI。Neovim 0.12+、Node.js 22+、`pi-acp` または `opencode` が必要です。VSCode の Neovim 拡張からは読み込みません。`:ChatPreview` はダミー画面、旧 CodeCompanion は明示的なコマンド専用です。

- `:AgentChat pi` / `:AgentChat opencode`：現在のディレクトリで開始、または再接続。
- `:AgentChatNew [pi|opencode]`：別のセッションを開始。
- `:AgentChatSessions`：起動中の中間プロセスが管理する全セッションを表示。
- `:AgentChatActiveSessions`：現在のワークスペースで再接続できるチャットを右側の分割に表示。
- `:AgentChatContext`：開いているチャットのセッションコンテキストを表示。
- `:AgentChatRename`：開いているチャットの表示名を変更。
- `:AgentChatImport [session UUID]`：現在の作業ディレクトリに保存済みの Pi セッションをコピーして開く。引数なしなら一覧から選択。OpenCode の履歴取り込みには対応していません。
- `:AgentChatChronicle`：現在の会話の振り返りを依頼する下書きを作成します。`gO` →「Chronicle: このセッションを振り返る」または入力欄の `/chronicle` でも呼び出せます。自動送信は行いません。
- `:AgentChatCheck`：現在の Neovim から Node.js、mise、pi-acp、Pi、OpenCode がどのパスに解決されるかを確認。セッションは開始しません。
- `:AgentChatRestart`：確認後、中間プロセスを再起動し、起動中だった Pi セッションの履歴と表示名を自動で復元します。開いていたチャットも再度開きます。
- `:AgentChatShutdown`：確認後、中間プロセスと全セッションを終了。

## 配置

リポジトリ内では `home/dot_config/nvim/plugins/agent-chat.nvim` がプラグインのルートです。適用後は `vim.fn.stdpath('config')` 配下の `plugins/agent-chat.nvim` を `runtimepath` に追加します。コマンドはルート内の `plugin/agent_chat.lua` で登録し、Lua のエントリーポイントは `require('agent_chat')` です。

`lua/agent_chat/` は責務ごとに分けています。

- `core/`: コマンド文字列の変換、Chronicle の下書き、セッション別スナップショットの識別と競合検知ロジック。Neovim に依存しません。
- `ui/`: チャットの表示・入力、セッション選択、レビューコメント、バッファ用キーマップのフック。
- `integrations/`: broker との通信と Node.js の解決、blink.cmp の補完、Neovim のバッファからの添付情報の取得、プロジェクト指示の検出、`ai-review.nvim` との連携（送信前の自動スナップショット・差分レビュー・Undo）。

中間プロセスを起動するときは、`lua/agent_chat/integrations/broker_client.lua` が自身のソースファイルの位置から同じプラグイン内の `broker/server.mjs` を特定し、ファイルが存在することを確認します。`runtimepath` から中間プロセスのスクリプトを検索することはありません。

## キーバインド

プラグイン単体ではグローバル・バッファローカルのキーバインドを登録しません。以下はこの dotfiles の設定です。Neovim 設定側の `lua/keymapping/agent_chat.lua` に定義し、グローバルは `require('keymapping.agent_chat').setup()`、バッファ側は `require('agent_chat.ui.keymap_hooks').setup(require('keymapping.agent_chat').buffer)` で設定します。

| キー | 操作 |
| --- | --- |
| `<leader>cc` / `<leader>cn` | チャットを開閉・再接続 / 新しいチャット |
| `<leader>cs` | 現在のワークスペースで再接続できるチャットだけを右側の細い分割に表示。実行中・待機中・完了後のチャットを含み、保存済み履歴は含まない |
| `<leader>cS` | 現在のワークスペースのチャットと Pi の履歴を下側の分割に表示。履歴を選ぶと元を変更せずコピーして開く |
| `Ctrl+L`（一覧内） | セッション一覧と状態を再取得。どちらの一覧も `j` / `gj` で次の候補、`k` / `gk` で前の候補へ移動し、`Enter` で開く、`Esc` / `q` で閉じる |
| `d` / `D`（セッション一覧内） | 再接続できる行で「終了する」を選ぶと、そのセッションだけを終了して一覧を更新。応答・送信待ち・下書きは破棄し、保存済み履歴は削除しない |
| `<leader>ca` / `<leader>co` | アクション一覧 / 開いているチャットのモデル・推論設定 |
| `<leader>ci` / Visual `ga` | 現在行または選択範囲を AgentChat の下書きに添付。Visual `ga` は選択範囲のみ |
| `<leader>cf` / `:AgentChatAttachFile` | 現在のファイル全体を下書きに添付 |
| `<leader>cR` / `<leader>cm` | `ai-review.nvim` の差分レビュー / 現在行・選択行への AgentChat レビューコメント |

CodeCompanion は `:CodeCompanionChat`、`:CodeCompanion`、`:CodeCompanionCodeReview`、`:CodeCompanionPiSessions` などの明示コマンドでのみ起動します。旧 `<leader>cL` キーは廃止しました。通常の `:SessionRestore` は会話を起動せず、チャットに再接続する場合は `<leader>cs`、保存済みの履歴から開く場合は `<leader>cS` を使います。

## 操作

- `<leader>cS` はすぐに下側の一覧を開きます。切り替え可能なチャットから先に表示し、Pi の履歴は読み込みが終わり次第追加します。履歴の読み込み中でもチャットを選べます。タイトル（未設定なら最初の依頼）と、異なる場合は直近の依頼を表示します。再接続できるセッションでは、バックエンド名の横にコンテキスト使用率と上限（例: `Pi(10%/1.1M)`）を表示します。`Ctrl+L` で更新でき、報告されていない値は推測しません。最後のターンの終了時刻と、実行中・完了・停止・失敗を確認できます。終了後にチャットの末尾を表示していないターンには「未確認」が付きます。確認状態は現在の Neovim 内でのみ保持します。Pi のサブエージェントの実行セッションはどちらの一覧にも出しません。また、元の Pi セッションとそのコピーのうち、片方がもう片方の全記録を含む場合は、短い方を省略します。内容が分岐した履歴と、同名でも別に始めたチャットは残ります。省略した履歴は `:AgentChatImport` で開けます。

- 右側のチャット欄は、最上段にモデル、その下にセッションタイトルと最後に送った依頼の冒頭を固定表示します。依頼は会話欄と同じ右寄せの吹き出しで、本文は最大2行です。下書き・送信待ち・添付本文は表示しません。会話はその下でスクロールし、さらに下に独立した入力欄があります。左の編集ウィンドウとは `Ctrl+w` で移動でき、境界で幅を変更すると会話も再整形されます。実行履歴と承認前の差分は下側の分割で確認できます。
- `gO` →「セッションタイトルを変更」または `:AgentChatRename` で、チャット欄と再接続用の一覧に出る表示名を変更できます。空欄で確定すると元の表示に戻ります。表示名は同じセッションを開き直しても残り、Pi / OpenCode の履歴ファイルは変更しません。
- セッションの起動・再接続・履歴の読み込みを待つ間も、入力欄が先に開きます。「ロード中…」の間に下書きを書けますが、送信はセッションが開いてからです。
- 会話欄で `i` / `I` / `a` / `A` / `o` / `O` を押すと、下書きを変更せず入力欄へ移動し、カーソル位置で Insert モードに入ります。
- 入力欄は通常の Neovim バッファ。Insert の `Enter` は候補確定または改行、**Normal の `Enter` だけが送信**。
- この dotfiles では、応答が正常に終わると、チャットを閉じていても通知します。通知のタイトルには Pi / OpenCode とチャット名（なければ作業フォルダ名）、本文にはそのターンで送った依頼の冒頭を表示します。添付や回答の本文は載せません。WezTerm へ通知できない場合は `vim.notify` を使います。停止やエラーでは完了通知を出しません。
- 応答中の `Enter` は、入力をそのチャットの送信キューに追加します。現在の応答が正常に終わると、待っているメッセージを順番に送信します。「送信待ち」の行で `Enter` を押すと、まだ送っていない項目を取り消せます。応答の停止やエラーでキューは一時停止し、会話の再開行で `Enter` を押すまで送信しません。キューはチャットを切り替えても残りますが、中間プロセスを終了すると破棄されます。
- 入力欄の `/` は AgentChat 自身の操作（`/chronicle`）、`\` は Pi / OpenCode が公開したコマンド・Skill の補完です。公開されている `\inspect` のようなコマンドは、送信時に ACP 向けの `/inspect` に変換します。未公開の名前やパスは変換しません。`Ctrl+Space` / `Ctrl+n` / `Ctrl+p` は既存の `blink.cmp` 設定を使用します。デモ用 Skill は `:ChatPreview` のみです。
- Normal モードの `Tab` で会話と入力欄を切り替えます。会話本文と `> Read - ファイル名`、`> Edit - ファイル名`、`> PowerShell - コマンド`、`> SubAgent - モデル名 · 料金 · tokens` などは実行順に表示します。操作の完了通知は元の行に反映されます。ツール行は個別に `Enter` で展開／折りたたみ。Read を開くとバックエンドから返った読み取り結果を表示します（元のファイルは読み直しません）。チャット内の Normal `ga` は Pi / OpenCode の切り替えです。
- `gl` / `:AgentChatTools` で全ターンの実行履歴を開きます。同じ折りたたみ表示で、各 SubAgent の指示、作業経過、使用モデル、報告料金、結果を確認できます。複数の子がいる呼び出しは展開後に子ごとの行が現れます。表示するトークン数は報告された入力・出力・キャッシュ読み込み・書き込みの合計です。Pi のバックグラウンド実行は、完了時の報告または親セッションと実行 ID が一致する `pi-subagents` のローカル完了記録から元の行を更新します。完了前や記録がない場合は数値を推測しません。
- `gO` / `:AgentChatActions` はアクション一覧。ワークスペースで開いているファイルの未保存内容や Neovim の診断（Problems）を下書きに添付できます。対応しているエージェントでは `モデル・推論設定` から現在のセッション設定を変更します。
- Pi のチャットを開くと、検出した `AGENTS.md` などを会話欄の末尾（入力欄のすぐ上）に「指示（自動検出）」として表示します。送信前から表示され、ファイル本文は追加送信しません。作業ディレクトリ内のパスは相対表示です。
- `gO` →「セッションコンテキスト」または `:AgentChatContext` は、開いた時点のスナップショットを読み取り専用の下側分割に表示します。`Esc` / `q` で元のペインに戻ります。作業ディレクトリ（`cwd`）、バックエンド報告のモデルとコンテキスト使用量（不明は「未報告」）、未送信の下書き・送信待ちキュー・送信済み履歴それぞれの添付ラベル、Read ツールが報告した対象パスを確認できます。`AGENTS.md` などは添付と別欄に表示します。Pi のチャットでは、AgentChat がエージェントディレクトリ（既定は `~/.pi/agent`）と作業ディレクトリの祖先から指示ファイルのパスを検出します。各ディレクトリでは `AGENTS.override.md` を優先し、本文は開きません。`~/.pi/agent/extensions/agent-chat-context.ts` がターン開始時に Pi の読み込み済みファイルのパスを報告すると、両一覧の一致または片方だけにあるパスを表示します。Pi 固有の Git worktree の扱い、起動オプション、報告後のファイル変更による差は不具合とは限りません。最初の報告が届く前、拡張が無効なとき、または OpenCode ではバックエンドの自動読み込みは「未確認」です。`PI_CODING_AGENT_DIR` を変更している場合は、そのディレクトリの `extensions/` に拡張を配置してください。Read の対象パスは読み取り履歴であり、自動読み込みの有無や、現在もモデルのコンテキストに含まれることを保証しません。パネルはメタデータのみを表示し、ファイル本文の読み込みや送信は行いません。ACP に公開されない指示・システムプロンプト・選択された Skill・圧縮後の実プロンプトなどは確認できません。保存済み Pi 履歴についても、スナップショットにないメタデータを履歴の本文から推測して補いません。
- 会話の「承認待ち」の行で `Enter` を押すと、エージェントが提示した選択肢で回答できます。差分が提供されたときは読み取り専用で確認できます。差分を閲覧したり、選択を閉じたりするだけでは承認しません。CodeCompanion と同じく、会話欄・入力欄の Normal モードで `q` を押すと、チャットを閉じずに現在の応答を停止します。`Ctrl+C` でも停止できます。
- **Visual `ga`** はまだ AgentChat を開いていない状態でも使えます。現在の作業ディレクトリのチャットを開き、選択範囲を添付します。
- `ai-review.nvim` が読み込まれている環境では、AgentChat からプロンプトを送信する直前にセッション ID タグ付き（`[s:<session>]`）の Shadow Snapshot を作成し、そのセッションの比較ベースとして記録します（`vim.g.agent_chat_auto_snapshot = false` で無効化できます）。変更の確認や取り消しは `<leader>cR`（差分レビュー）、または `gO` / `:AgentChatActions` の「スナップショットを選択 (AiReview)」「変更をスナップショット時点へ戻す (Undo)」から実行できます。
- Undo 実行時に、対象セッションの基準スナップショット以降に別セッションのスナップショットが割り込んでいた場合は自動 Undo を中止し、競合しているファイル一覧と基準スナップショットをまとめた修正指示をチャットの下書きへ入れるフローを提示します（そのまま AI に競合解消を依頼できます）。割り込みがない場合は、Undo 直前に退避スナップショットを残したうえで復元します。
- `<leader>cR` は `:AiReview` を開きます。`<leader>cm` または `:AgentChatReviewComment` は、対象ファイルと行範囲をタイトルに表示するフローティングウィンドウを Insert モードで開きます。Insert の `Enter` で改行、`Ctrl+Enter`（Insert / Normal）または Normal の `Enter` で保存します。Insert の `Esc` は Normal に戻るだけで、Normal の `Esc` / `q`、またはウィンドウを閉じると保存せず破棄します。キーバインドなしでも、入力ウィンドウ内で `:ReviewCommentSave` / `:ReviewCommentCancel` を使えます。
- レビューコメントは Git リポジトリ単位で保存します（Git 管理外は作業ディレクトリ単位）。保存した本文は対象行または選択範囲の先頭行の直上に `💬` 付きの仮想行で表示されます。ファイルやバッファの本文には書き込まず、開き直したときにも表示されます。AiReview の base 側と現在のファイルでは別々に表示します。`gO` →「レビューコメント一覧」または `:AgentChatReviewComments` で編集・削除すると表示にも反映されます。`gO` →「レビューコメントを添付」または `:AgentChatReview` で、コメントを消さずに下書きへコピーできます。旧 CodeCompanion のコメントは移行しません。
- AgentChat のコード添付は `vim.g.agent_chat_send_code = false` で無効にできます。CodeCompanion の設定には依存しません。
- `<leader>cf` は現在の作業ディレクトリ内にあるファイルの編集内容を、未保存の変更も含めて下書きに添付します。チャットが閉じていれば開きます。64 KiB を超える場合は Visual `ga` で必要な範囲だけ選択してください。
- 入力欄の上部に「添付なし」または未送信の添付件数を表示します。パスや選択行の範囲は会話欄の「添付」行に1件ずつ表示され、その行で `Enter` を押すと、その1件だけ取り消せます。添付時点では送信されません。
- 送信済みの添付は、本文と分けて1件ずつ折りたたんで表示します。「> 添付」行にカーソルを置いて `Enter` で展開、もう一度で閉じます。エージェントには従来どおり添付内容も送ります。区切り情報のない既存の履歴は元の本文のまま表示します。更新前から中間プロセスが動いている場合は、作業終了後に `:AgentChatShutdown` で止めてからチャットを開き直してください。
- `Esc` でチャットを閉じても、ACP セッションは中間プロセスが持ち続けます。通信が切れたときは同じセッションに一度だけ自動で再接続を試します（再接続直後の再切断時は手動のみ）。失敗した場合は会話の「接続切断」行で `Enter` を押せます。メッセージや承認は自動で再送しません。送信の確認が取れない場合は元の文章と添付を下書きとして保持します。再送前に履歴を確認してください。下書きは同じ Neovim プロセス内でのみ保持します。

## Plan mode（Pi のみ）

1. Pi のチャットの入力欄に `\planon` と入力し、Normal モードの `Enter` で送信します。タイトルに `[PLAN]` が出たら、調査・計画を依頼します。
2. 計画を確認し、必要ならそのまま追加調査や修正を依頼します。
3. 実装に進むときは `\planoff` を送り、`[PLAN]` が消えたことを確認してから、別のメッセージで実装を依頼します。解除だけでは実装しません。

切り替えコマンドは、応答・送信待ちがなく、添付のない状態で単独で送ってください。計画中に Pi がモデルへ公開するツールを、もともと有効だった `read`・`grep`・`find`・`ls` に絞り、それ以外の呼び出しは拒否します。シェル（PowerShell や Bash）、編集、サブエージェントも使えません。これは Pi のモデル用ツールの制限で、OS のサンドボックスではありません。

モードは同じ稼働中のセッションへの再接続では維持されます。新規セッションや履歴取り込みではオフから始まります。`\planon` / `\planoff` は `~/.pi/agent/extensions/agent-chat-plan.ts` が読み込まれた Pi チャットの `\` 補完に出ます。適用前から動いている broker は、作業終了後に `:AgentChatShutdown` で止めてからチャットを開き直してください。`PI_CODING_AGENT_DIR` を変更している場合は、そのディレクトリの `extensions/` に拡張を配置してください。

## Chronicle

Chronicle は AgentChat に標準で入っている振り返り用の下書きです。VS Code の Chronicle や GitHub Copilot CLI のセッション検索には接続しません。入力欄で `/chronicle` を Normal の `Enter` で確定すると依頼文に置き換わります。内容を確認してからもう一度 `Enter` で送信します。`:AgentChatChronicle` やアクション一覧から呼んだ場合も、既存の下書きや添付を上書きしません。

現在の会話の範囲で、成果と残件、認識違い・手戻り、次回の依頼や `AGENTS.md` の改善案を求めます。AgentChat は他の履歴を探したり、ファイルを更新したりしません。送信する指示も、ツールを使わず提案だけを返すよう依頼しますが、バックエンドの権限を変更するものではありません。

## 料金表示

チャット上部ではモデル・料金・コンテキスト使用量を右寄せで表示します。幅が足りない場合もモデルの直下はタイトルのままで、料金と使用量は直近の依頼より下に回ります。会話欄では最新の AI 返信の直下に、そのセッションのモデル名と累計額を右寄せで表示します。必要に応じてモデル名を短縮し、円換算や内訳は上部に残します。`tokens: 6k/10k(60%)` はコンテキスト枠の使用率です。`all` はセッション累計です。Pi では、同じセッション・作業ディレクトリの保存ファイルをターン終了時に読み、計上済みの `main`（親）と `sub`（子）を分けて表示します。ACP に累計がある場合は照合し、一致しない場合や記録が不完全な場合、OpenCode など内訳が取れない場合は `main` と `sub` を `未報告` とします。ツール履歴の子の報告額を足し引きせず、完了通知だけの未計上分は含めません。

セッション報告額はバックエンドの累計で、AgentChat が現在のモデル単価で再計算するものではありません。Pi では各呼び出しで記録された費用を合計するため、途中でモデルを切り替えても過去分は当時の金額のままです。子の利用量が親セッションに記録された場合（通常の同期 SubAgent、または `subagent_wait` で回収・計上されたバックグラウンド実行など）は子の費用も含まれます。完了通知だけの子など、未計上のものは含まれません。AgentChat は二重計上を避けるため、子の表示額をセッション報告額に足しません。OpenCode は実際に受け取れた報告値だけを表示します。ドルから円への換算は概算で、`PI_USD_JPY_RATE`（既定 150）を使います。

## 実装範囲

Neovim は表示と編集だけを担当し、`broker/server.mjs` がループバック上の認証付き IPC と ACP stdio を担当します。エージェント自体はユーザー権限で動作するため、IPC の保護はエージェントのサンドボックスではありません。ACP のファイル・ターミナル操作はクライアント機能として公開していません。SubAgent の詳細はエージェントがツールイベントに載せた範囲です。Pi の `pi-subagents` が提供する子単位の情報に対応していますが、ACP に届かない子の内部推論や対話をファイルから収集したり、切断した子を監視し続けたりはしません。判断理由も確認したい場合は、依頼に「結論と、判断理由・確認手順の要約も返して」と含めると、子が返した説明を結果欄で読めます。OpenCode のツール履歴も表示できますが、子単位のモデル・料金・指示はバックエンドが提供する形式に依存します。更新前から起動していた中間プロセスはタイムライン情報を持たないことがあります。作業が終わってから `:AgentChatShutdown` を実行し、Neovim を再起動して `<leader>cS` または `:AgentChatImport` の履歴から開き直すと再読込されます。

AI の回答は、新規でも保存済みセッションから取り込んだものでも、発言単位で Markdown を描画します。見出し、箇条書き、引用、コードブロックに加え、Neovim の Markdown パーサーで太字・斜体・取り消し線・インラインコード・リンク・表を整形します。表はペインの横幅に合わせて折り返します。Web リンクはカーソルを置いて `gx` を押したときだけ開きます。ストリーミング中はプレーンテキストで、閉じていないフェンスは後続の発言に波及しません。会話は中間プロセスのメモリに保持し、中間プロセスの再起動後の履歴復元は行いません。

保存済み Pi セッションの一覧は `PI_CODING_AGENT_DIR`（未指定なら `~/.pi/agent`）の `sessions/` を現在の作業ディレクトリで絞り込みます。履歴が多い場合は、更新の新しいファイルを優先し、読み込み上限内で取得できた履歴を表示します。一覧にない履歴も、セッション ID が分かれば `:AgentChatImport <ID>` で指定できます。取り込みでは元の `.jsonl` を書き換えず、別の UUID のコピーだけを `session/load` で開きます。会話は選択時点の履歴で、元セッションとの同期はしません。続きのやり取りはコピーに保存されるので、中間プロセスを止めたあとも、次回はそのコピーを再度取り込めます。子エージェントの履歴は元の記録と ACP の再生内容に含まれる範囲です。保存ファイルにツール呼び出しの位置が残っていれば、ACP 復元で本文がまとめられても元の位置にカードを表示します。過去のライブ進捗や元の時刻は再現されない場合があります。

Windows では `PATH` 上の `.exe` / `.cmd` / `.bat` を扱い、必要なら `mise which` で既にインストール済みの実行ファイルを探します。WinGet で mise がインストールされていれば、mise が Neovim の `PATH` にない場合も探します。明示する場合は `CHAT_BRIDGE_NODE_PATH`（Node の絶対パス）または `CHAT_BRIDGE_MISE_PATH`（mise の絶対パス）を設定できます。通常は不要です。

異常終了で接続情報が残った場合は、中間プロセスが動いていないことを確認してから、`vim.fn.stdpath('state')` 配下の `chat_bridge/endpoint.json` と `chat_bridge/endpoint.json.lock` を削除します。通常終了には `:AgentChatShutdown` を使ってください。

## テスト

リポジトリのルートで実行します。ヘッドレステストは必要な `runtimepath` とキーバインドを自分で設定するため、ユーザーの `init.lua` は読み込みません。

```sh
node --test test/agent_chat_plan.test.mjs test/pi_sessions.test.mjs test/pi_subagent_results.test.mjs test/chat_bridge_executables.test.mjs test/chat_bridge_broker.test.mjs
nvim --headless -u NONE -i NONE -l test/chat_preview.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_markdown.lua
nvim --headless -u NONE -i NONE -l test/chat_preview_context.lua
nvim --headless -u NONE -i NONE -l test/chat_preview_transport.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_reconnect.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_lifecycle.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_sessions.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_tools.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_session_context.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_review.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_review_comment.lua
nvim --headless -u NONE -i NONE -l test/agent_chat.lua
nvim --headless -u NONE -i NONE -l test/agent_chat_notify.lua
```

ヘッドレステストと Node の broker・PATH テストは、既定ではリポジトリ内のプラグインを使います。適用済みのプラグインとキーバインドを検証するには、`CHAT_BRIDGE_TEST_APPLIED=1` を設定して実行します。Node のモジュール単体テストはリポジトリ内のソースを使います。

```sh
CHAT_BRIDGE_REAL_PI_SMOKE=1 node --test test/chat_bridge_broker.test.mjs
```

```powershell
$env:CHAT_BRIDGE_PATH_SMOKE = '1'
node --test test/chat_bridge_path.test.mjs # Windows + mise
Remove-Item Env:CHAT_BRIDGE_PATH_SMOKE
```

`CHAT_BRIDGE_PATH_SMOKE=1` では実機の Neovim と配布済み `pi-acp` / Pi を、通常の npm パス、shim だけのツールパス、Windows システムだけの PATH 等で起動します。モデルへは送信しません。通常のテストは模擬の Pi / OpenCode を使用します。`CHAT_BRIDGE_REAL_PI_SMOKE=1` では実機の Neovim / `pi-acp` / Pi でコピーの読み込みと送信を検証します。モデル接続先は検証用のローカル HTTP サーバーで、元のセッションや課金 API には触れません。
