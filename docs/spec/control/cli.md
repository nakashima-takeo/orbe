---
title: Orbe CLI（orb）
description: タブ内・外から Orbe 自身の設定/ワークスペース/タブ/エージェント/セッション/ハーネスの拡張と設定/カレンダー/ジョブを操作する `orb` CLI。config/ws/tab/agent（spawn・resume・prompt）/session/harness/calendar/job/wait サブコマンド・socket 文脈解決・終了コード契約
updated: 2026-12-31
---

# Orbe CLI（`orb`）

ユーザー/AI がタブ内・外から Orbe 自身を構成・操作する CLI。[制御 API](api.md) の control.sock を直に叩く薄い socket クライアント（GhosttyKit/AppKit 非依存・Foundation のみ）。**PATH 上のコマンド名は `orb`**——`.app` の GUI 実行体 `Orbe` と別名にしてあるのは、大文字小文字を区別しないファイルシステムでは `orbe` と `Orbe` が同じ名前になり、GUI 本体のディレクトリが PATH にあると、どちらが動くかが PATH の並びで決まってしまうため。設定変更は GUI 設定パレット（[settings](../palette/settings.md)）と同一の適用経路を control 越しに使う。

## サーフェス

### 設定・ワークスペース（インスタンス/WS 単位。タブ非依存）

- `orb config list [--workspace [<id|current>]] [--json]` … 設定の現在値・scope・domain。
- `orb config get <key> [--workspace [<id|current>]] [--json]` … 単一設定（クライアントが list から抽出）。
- `orb config set <key> <value> [--workspace [<id|current>]]` … 設定適用。`key` は設定パレットと同じ安定 kebab key。値型は key ごと（数値〔`harness-fallback-threshold`（`100` / `95` / `90` / `85`）・`job-default-interaction-timeout`（秒）を含む〕／真偽〔`true/false/on/off/1/0`〕／文字列〔`default-agent`・`harness-approval-policy`（`ask` / `auto` / `never`）・`harness-fallback-overage`（`never` / `after-plan`）・`job-default-approval-policy`（`ask` / `auto` / `never`）・`job-default-interaction-policy`（`wait` / `fail`）・`agent-command-{claude,codex,agy}`・`harness-adapter-command-{claude,codex,agy}` を含む〕／map〔`agent-state-icons`・カスタム音源の 2 件。CLI からは設定できず、設定パレットから入れる。`unset` は効く〕）。アプリ全体専用の `harness-fallback-threshold` / `harness-fallback-overage` を除き、`--workspace` で上書きできる（この 2 つに `--workspace` を添えると、control が拒否して exit 1）。正規化される設定（起動コマンドの前後 ASCII スペース除去）は control が返した正規化後の値を出力する。
- `orb config unset <key> [--workspace [<id|current>]]` … 上書きを解除して継承へ戻す。`--workspace` 省略は global 明示値の除去、指定はその WS 上書きの解除。
  - `--workspace` の値: フラグのみ＝アクティブ WS、`<id|current>` 指定＝**その WS**（非アクティブ可）。無指定は `set`/`unset` が global を書き、`list`/`get` はアクティブ WS の上書きを重ねた実効値を読む。
  - フラグを取り切った残余が位置引数の席に収まらなければ usage エラー（exit 2）。`--workspace=<id>`（= 区切り）・綴り誤り・2 個目の `--workspace`・席から溢れたトークン（`config set <key> <value> <余り>`）はここで落ちる——黙って捨てると exit 0 のまま指定と違う WS を触ることになる。`-` 始まりを値として通す席は `config set <key> <value>` の `<value>` だけで（`config set font-size -1`）、`<key>` の席は通さない。
- `orb ws list [--json]` / `ws new <name> [--dir <path>]` / `ws rename <id|current> <name>` / `ws dir <id|current> <path>` / `ws switch <id>` / `ws rm <id|current>`
  - `--workspace` は取らない（対象は位置引数の `<id|current>`）。フラグを取り切った残余が位置引数の席に収まらなければ usage エラー（exit 2）。位置引数（`<name>`・`<id|current>`・`<path>`）はいずれも `-` 始まりを取らないので、tab と同じく**位置引数の席にも例外を設けない**。黙って捨てると `ws new <name> --dir=<path>` も `ws new <name> <path>`（`--dir` の書き忘れ）も、既定 root の workspace を exit 0 で作ってしまう。
  - `ws dir` の `<path>` は、`--dir` の値と同じく空（空白だけの形も含む）も取らない（usage エラー、exit 2）。`orb ws dir current "$DIR"` の `$DIR` が空のときに、root を今いる場所へ書き換えないため。
  - `ws list` の人間向けの列は `id 名前 root`（アクティブに `*`）で、`tabCount` などほかの値は `--json` にだけ出る。

### tab（タブ操作）

`close`・`text`・`send`・`key` は、[呼び出し元のタブを特定できるとき](#文脈解決)に限り `<tab>` を省略できる。別インスタンスの操作には、宛先の `orb tab list` に表示されるタブ ID を指定する。

- `orb tab list [--workspace <id|current>] [--json]` … タブ一覧（`--json` は `list_tabs` の結果を透過出力し `tabId`/`workspaceId`/`workspaceName`/`kind`/`title`/`cwd`/`agentState`/`agentSessionId`/`active` を含む。`kind` は `--json` にだけ出力し、人間向けの TSV 列は `tabId`・`ws:<workspaceId>`・`title`・`cwd`・`agentState` で構成し、接続済みハーネスタブの `agentState` も同じ列へ出力する。列の中の制御文字は空白に置き換える）。`--workspace` は `list_tabs` の `workspaceId` として渡り、今ある workspace のどれでもない ID は control が拒否する（exit 1）。人間向けの `*` は「前面 workspace で選択中」のタブ 1 枚に付く——`active` は背景 workspace でも true になりうるので、前面かは workspace 一覧と合わせて判定する。
- `orb tab new [--workspace <id|current>] [--dir <path>] [--cmd "…"]` … 新タブを開く。新 tabId を返す。
- `orb tab close [<tab>]` … GUI の Cmd+W と同一（アクティブ WS の最後のタブを閉じても、0 タブの空状態で残す）。
- `orb tab focus <tab>` … 別 WS なら activate 込み。位置引数必須。
- `orb tab text [<tab>] [--scrollback] [--json]` … 画面テキスト。`--scrollback` で履歴全体、既定は最新の画面。まだ起動していない休眠中のタブには画面が無いので、エラーになる（exit 1）。人間向け出力は**捕捉した画面をそのまま**書き、末尾改行を足さない——整形された報告ではなく中身なので、`orb tab text > snapshot.txt` が画面を再現できる必要がある。
- `orb tab send [<tab>] (--text <text> | --stdin)` … ペースト相当でテキストを送る。**enter は押さない**（実行は `tab key --key enter` が担う。送信と実行を分けるのは、送った内容を確かめてから走らせられるようにするため）。`--text` と `--stdin` はちょうど一方が必須で、`--stdin` を明示必須にしたのは、引数を書き損じたときに CLI が黙って標準入力を待って固まらないため。
- `orb tab key [<tab>] --key <key>` … 名前付きキー 1 打。キー名の語彙は control が持ち、CLI は弾かない（`--help` の一覧は人が読むための写しで、ドリフトはテストが落とす）。
  - `--workspace` を取るのは `tab list` と `tab new` だけ（値必須。bare は usage エラー）。他の tab コマンドは取らない。
  - フラグを取り切った残余が位置引数の席に収まらなければ usage エラー（exit 2）。tab の id は常に正なので、config 系と違い**位置引数の席にも例外を設けない**（先頭から検査する）。黙って捨てると `ORBE_TAB` 既定へ落ち、`tab close` では指定と無関係な現タブが exit 0 のまま消えてしまう。`tab new <path>`（`--dir` の書き忘れ）はアクティブ WS の既定 cwd にタブを開く。

### エージェント（起動・再開・対話）

- `orb agent list [--workspace <id|current>] [--json]` … 指定 workspace（省略はアクティブ WS）で利用可能な外部エージェント CLI（`claude` / `codex` / `agy`。PATH 検出 ∪ 実効カスタム起動コマンド）。人間向け出力は、既定起動が `command\tpath`、カスタム起動コマンド設定時が `command\t<path または ->\t<launchCommand>`。利用可能ゼロはエラーではなく空の結果。
- `orb agent spawn [<agent>] [--text <text> | --stdin] [--workspace <id|current>] [--dir <path>] [--timeout-ms <ms>] [--json]` … 新しい端末タブで外部 CLI エージェントを起こし、**準備できるまで待つ**（外部 CLI 限定）。`<agent>` 省略は**対象 workspace の**実効 `default-agent` から外部 CLI を解決する（`default-agent` が `"harness"` のときは利用可能な外部 CLI の先頭へフォールバックし、明示的な `"harness"` 指定は `-32602` で拒否する）。`--text` / `--stdin` は会話の最初の入力（`spawn_agent` の `prompt`）で、どちらも省けるが、両方は渡せない（値の規則は `tab send` と同じ）。入力を添えた起動では agent がすぐその入力に取り掛かるので、`ready` は agent によらず偽で、続けて `agent prompt` を送らない。結果は `orb wait <tab> --kind agent_state --kind tab_closed --after <seq> --json` で待つ。`<seq>` は `agent spawn --json` の応答から取る。待ち終える条件と、時間切れ（exit 124）からの待ち直し方は、[api の手順](api.md#エージェントのターンの終わりを待つ手順)に従う。
- `orb agent resume <agent> <session-id> [--workspace <id|current>] [--dir <path>] [--timeout-ms <ms>] [--json]` … 既存セッションを継いで起こす（外部 CLI 限定）。`<session-id>` の出所は `orb tab list --json` の `agentSessionId`。
- `orb agent prompt <tab> (--text <text> | --stdin) [--timeout-ms <ms>] [--json]` … エージェントに問うて答えを待つ。テキストを送って enter を押し、その後に初めてターンが止まった状態で返る。`<tab>` は必須で `ORBE_TAB` に落ちない（自タブのエージェントに問う形は無い）。`--text` / `--stdin` の規則は `tab send` と同じ。

いずれも外部 CLI の GUI 起動（⌘⇧A / ⌘⇧C）と**同じ端末タブ生成経路**を通る（`harness` の起動は対象外）。CLI と GUI で起動のされ方が割れると、その差は「GUI からは動くが CLI からは動かない」という遠い形で出るため、経路を分けない。

`--workspace` でその workspace にタブを開けるが、**前面化はしない**——見ている画面を CLI が勝手に奪わないため。前面化は `orb tab focus` が明示的に担う。開いたタブは前面化を待たずに `tab text` / `tab send` / `tab key` が効く。

`spawn` も `resume` も、対象 workspace にカスタム起動コマンドが設定されていればそれを `/bin/sh -c` で実行し、未設定なら解決済みの絶対パスを起動する。`resume` はエージェント自身の再開コマンドの形で、起床の時点で所属 workspace の実効カスタム起動コマンドまたは注入 PATH から解決する（永続復元の resume と同じ形）。どちらも既定で「準備できた」（起動後の最初の `idle` 報告）まで待つ——待つのは起動時の `idle` を hook で報告する agent（claude）だけで、codex / agy は準備できたことを待てないので、即返る。人間向け出力は準備できたときだけ行末に ` ready (session <id>)` を添え、`--json` は `ready` / `agentSessionId` / `timedOut` で区別できる（[api](api.md)）。既定 timeout は 30 秒で、時間切れは exit 124 だがタブは開いている（`--json` は tabId を含む result を stdout に出し、人間向けは spawned 行を stdout・`timed out` を stderr に書く）。

`prompt` は「入力欄が空いている状態にだけ届く」動詞で、対象が `working` / `waiting` なら何も送らずエラー（exit 1）——`waiting` へのテキスト送信は承認の確定になるため。waiting への応答は `tab key` で行う。エージェントが終了か一時停止でシェルのプロンプトに戻ったタブにも、何も送らずエラー（exit 1）——テキストがシェルのコマンドとして動くため（見分けられない場合は [api](api.md#ツール)）。既定 timeout は 1 時間。人間向け stdout は**答えの文言だけ**（`done` なら最終応答。失敗したターンなら失敗の文言。`waiting` なら質問文か、何の承認かを示す文言。無ければ空）で、`answer=$(orb agent prompt …)` の形で受けられる。止まった状態は終了コードで伝える（下記）。`waiting` で返った後の最終応答は、`spawn` と同じ `orb wait` で待つ。`--after` には、`agent prompt --json` か、答えを送った `tab key --json` の応答の `seq` を渡す（[api の手順](api.md#エージェントのターンの終わりを待つ手順)）。

### session（閉じたエージェントセッションの記録と復元）

[寿命ログ](../platform/session-log.md)を読み、閉じたまま戻っていないセッションを戻す。全 workspace 横断。

- `orb session log [--since <iso|30m|2h|3d>] [--until <iso>] [--limit <n>] [--session <id>] [--json]` … `session_log` をそのまま。人間向けは 1 行 1 イベント（`ts event command sessionId workspace cwd title origin[/reason]` のタブ区切り。`title` は closed だけが持ち、opened は `-`。各列の制御文字——hook 由来の `title`・`reason` や OSC 7 由来の `cwd` に混じりうるタブ・改行・ESC 等——と、文字の向きを変える制御文字は空白に置き換える。それ以外の書式文字〔ZWJ でつないだ絵文字など〕は残す）。`--since` の相対指定（`<n>m|h|d` のみ）は CLI が ISO へ直してから送る（`--until` は ISO のみ）。切れた分（`truncated`）は stderr で告げる。
- `orb session closed [--since …] [--json]` … 閉じたまま戻っていないセッションを、同じ事故で閉じた群（`gesture` 以外の同じ origin が 5 秒以内に続くもの）にまとめて新しい順に出す。`session_log` と `list_tabs` を突き合わせた派生ビューで、CLI が組む。群の代表時刻は群の最古の `closed` の `ts` で、群の一部を復元しても動かない。`--since` は群をその代表時刻で絞る——群を切る範囲は変えない（範囲が変わると代表時刻が動き、`restore --at` で解けなくなる）。人間向けは群ごとに見出し行（`at`、件数、origin）を出し、続けて 1 行 1 セッション（先頭列を空けた `command sessionId workspace cwd reason` のタブ区切り。`reason` が無ければ `-`。制御文字の扱いは `session log` と同じ）。`--json` は `{groups:[{at, origin, sessions:[event…]}]}`。
- `orb session restore <session-id>... [--json]` / `orb session restore --at <iso> [--json]` … `restore_sessions`。`--at` は `session closed` が出した `at` をそのまま渡し、その `at` を持つ群すべての全員を戻す（受理した ISO はミリ秒付きに正規化してから完全一致で照合する。ミリ秒を省いた値は `.000` として扱う）。id の数が `restore_sessions` の 1 回の上限を超えれば分けて送る。id ごとの status を出し、`unknown` が 1 つでもあれば exit 1。`--workspace` は無い——戻す先はログが決める。

### harness（ハーネスのプラグイン・エージェント・優先順・信頼）

ハーネスの拡張カタログと設定 DB を端末から点検・修正し、プラグインを登録・更新する。各サブコマンドは制御 API の `harness_*` 動詞（[api](api.md#ハーネスの拡張と設定の動詞)）へ 1 対 1 で乗る。

- `orb harness status [--workspace <id|current>] [--dir <absPath>] [--json]` … カタログ全体（プラグイン・単発の要素・診断・リポジトリの信頼・設定 DB の状態）。スキルの要素行は `skill 名前 状態 上書きの関係 相対パス 説明`、エージェントの要素行は `agent 名前 状態 上書きの関係 相対パス 指示の有無 説明` のタブ区切り。状態は `active` / `inactive` / `invalid` と、Orbe が起動しない MCP サーバーの `skipped`。MCP サーバーの行の末尾は、[接続に使う名前](../agent/harness.md#同じ名前の-mcp-サーバー)が定義の名前と違えば `as:<名前>`、同じなら `-`。診断は重大度（`error` / `warning` / `note`）から始まり、スキルとエージェントの名前に相対パスを添える。
- `orb harness plugin list [--workspace <id|current>] [--dir <absPath>] [--json]` … 1 行 1 プラグイン（`名前 由来 状態 有効・無効 上書きの関係 要素数… diag:N notes:N 取得元` のタブ区切り）。取得元は `local:<パス>` か `github:<リポジトリの名前>@<コミットの先頭 7 桁> auto:<on|off>` で、リポジトリ層のプラグインは `-`。最後の確認か更新が失敗しているときは、末尾に ` failed:<理由>` を付ける。`skills` と `agents` は異なる名前の数、`diag` は全ファイルのエラーと警告の合計、`notes` は注記の合計とする。カタログに無いプラグインへの DB の設定も、由来の列に `orphaned` / `unknown` を出して末尾に並べる。`orphaned` はユーザー層と対象ディレクトリ（`--dir`、省略時は workspace の rootPath）のリポジトリ層に見当たらないことを示し、他リポジトリや別 worktree での使用は判定しない。DB の設定は名前で全リポジトリに効くため、それらで使っていないことを確かめたうえで `plugin unset` で消せる。
- `orb harness plugin enable|disable|unset <plugin> [--workspace <id|current>] [--json]` … `--workspace` 無しは global を書く。`unset` は workspace の上書きの解除、global では既定（有効）へ戻す。
- `orb harness plugin register <absPath|owner/repo|url> [--plugin <name>]... [--auto-update] [--json]` … [プラグインの登録](../agent/harness.md#プラグインの登録取得更新)。`/` で始まればローカルフォルダ、ほかは GitHub とみなす。登録したものは `registered: 名前 取得元` の形で出し、失敗した項目は stderr に出し、失敗が 1 つでもあれば exit 1。マーケットプレイスで `--plugin` が無く、選ぶ必要があるときは、何も登録せずに項目を stderr に並べて exit 2。`--plugin` と `--auto-update` は、ローカルフォルダには使えない。終わる前に止めると、登録を取り消す。
- `orb harness plugin update <plugin> [--json]` … GitHub のプラグインを更新し、`updated: 名前 前のコミット -> 今のコミット` か `up to date: 名前 コミット` を出す。途中で止めても、更新は Orbe で続く。
- `orb harness plugin auto-update <plugin> <on|off> [--json]` … 自動更新の切替。
- `orb harness plugin unregister <plugin> [--json]` … 登録の解除。ローカルフォルダの中身と、有効・無効の設定は残る。
- `orb harness agent list [--workspace <id|current>] [--dir <absPath>] [--json]` … 1 ファイルにつき `名前 由来 状態 上書きの関係 相対パス 説明` の 6 列をタブ区切りで出力する。
- `orb harness priority list [--json]` … アプリ全体の優先順を、1 行 1 候補の `順位 CLI モデル 用途メモ` のタブ区切りで出す（メモが無ければ `-`）。未設定なら何も出さない。
- `orb harness priority set <cli>:<model>... [--json]` … 優先順を、渡した候補の並びへ置き換える。候補は最初の `:` で CLI 名とモデル名に分ける。候補はメモなしになる。
- `orb harness priority set (--file <path> | --stdin) [--json]` … 優先順を、JSON の配列 `[{"cli", "model", "note"?}]` で置き換える。空の配列は解除（`unset: priority`）。候補の引数・`--file`・`--stdin` のどれか 1 つだけを渡す。どれも無い・2 つ以上・読めない・配列でないは usage エラー（exit 2）、要素の誤りは制御 API の拒否（exit 1）。
- `orb harness priority note <cli>:<model> (--text <note> | --stdin | --clear) [--json]` … 優先順にある候補 1 つの用途メモを書き換える。`--text`・`--stdin`・`--clear` のうち 1 つだけを指定する（違反時は exit 2）。`--stdin` は末尾の改行（`\r\n` または `\n`）を最大 1 つ除き、残った改行は制御 API が拒否する。0 バイト・改行 1 つのみ・空白のみの標準入力は `--clear` と同じくメモを削除し、`cleared: <cli>:<model>` を出力する（exit 0）。保存時は `ok: <cli>:<model>` と保存したメモをタブ区切りで出力する。
- `orb harness priority unset [--json]` … 優先順を消す。
- `orb harness trust list [--json]` … 信頼の記録を `種別 パス 信頼した時刻` のタブ区切りで出す。workspace の場所を根拠にした信頼は含めない。
- `orb harness trust revoke <absPath> [--kind <git|directory>] [--json]` … 信頼を取り消す。`trust list` のパスも、削除済みのリポジトリのディレクトリも渡せる。渡したディレクトリに信頼がなお効いていれば（`stillTrustedScope`）、人間向け出力に、そのスコープを 1 行添える。別種のスコープの記録が残っているときは、それを取り消すコマンドも示す。[workspace の場所](../platform/workspace.md#信頼の根拠)を根拠に信頼が続いているときは、取り消せないので、workspace の場所であることを示す。信頼を記録できるのは信頼の確認カードと設定パレットだけで、`orb` からはできない。

`--workspace`（読む・書く設定の workspace）と `--dir`（リポジトリを探すディレクトリ）は独立した 2 軸で、併用できる。`--dir`・`trust revoke`・`plugin register` のパスは絶対パスで渡す——相対パス・`~` 始まりは usage エラー（exit 2）。`plugin register` に渡した `owner/repo` は、相対パスではなく GitHub のリポジトリとして扱う。`--dir` の実在と、プラグイン名・CLI 名・モデル名・`--kind` の検証は control が持つ（exit 1）。

人間向け出力の各セルは制御文字と文字の向きを変える制御文字を空白に置き換える——未信頼のリポジトリのファイルから読んだ文字列も出るため。カタログの一覧（`plugin list` / `agent list`）は、読込に欠けがあるかリポジトリが未解決のとき、stderr に `warning: catalog is incomplete (…); results may be partial` を 1 行出す（stdout の列は変えない。`--json` では `incomplete` と `repository.resolved` で分かるので出さない）。

### calendar

ジョブの予定が使う[カレンダー](../platform/jobs.md#カレンダー)を扱う。カレンダーはすべての workspace で共有するので、`--workspace` は無い。

- `orb calendar list [--json]` … 1 行 1 カレンダー（`calendarId 版 印 名前` のタブ区切り。無い値は `-`）。印は、保存した定義を読めないカレンダーの `unreadable`。
- `orb calendar get <calendar> [--json]` … 定義だけを stdout へ、版と読めない理由を stderr へ出す。
- `orb calendar set (--file <path> | --stdin) [--version <n>] [--json]` … 登録と書き換え。`calendarId 版` を出す。
- `orb calendar delete <calendar> [--json]`

### job（登録と確認）

[ジョブ](../platform/jobs.md#登録と書き出し)を端末から扱う。`calendar` と `job` の各サブコマンドは、制御 API の[ジョブの動詞](api.md#ジョブの登録と確認の動詞)へ乗る。

- `orb job list [--workspace <id|current>] [--json]` … 1 行 1 ジョブ（`workspaceId jobId 版 有効・無効 印 名前` のタブ区切り。無い値は `-`）。`--workspace` を省くと、すべての workspace。印は、workspace が無くなって残ったジョブの `missing-workspace`、保存した定義を読めないジョブの `unreadable`、[起動を繰り返しすぎて止めたきっかけ](../platform/jobs.md#起動を繰り返したときの停止)のあるジョブの `stopped-trigger`。2 つ以上なら `,` でつなぐ。
- `orb job get <job> [--workspace <id|current>] [--json]` … 定義だけを stdout へ、版・有効と無効・読めない理由と、`schedule` のほかのきっかけの状態（止めた理由、待っているできごとで起動する時刻、監視コマンドの前回の結果）を stderr へ出す。
- `orb job set (--file <path> | --stdin) --workspace <id> [--version <n>] [--json]` … 登録と書き換え。`jobId 版` を出す。
- `orb job dry-run (--file <path> | --stdin) --workspace <id> [--days <n>] [--json]` … [ドライラン](../platform/jobs.md#ドライラン)。stdout に `step stepId 秒`（上限が無ければ `-`）と `plan triggerId 日時` の行を、stderr に誤りと注意を出す。誤りがあれば exit 1。件数の上限を超えて省いた回があるときは、stderr で知らせる。
- `orb job enable|disable|delete <job> [--workspace <id|current>] [--json]` … `enable` は、止めたきっかけも再開する。
- `orb job export [--workspace <id|current>] [--json]` … [書き出し](../platform/jobs.md#書き出しと読み込み)。JSON を stdout へ出す。
- `orb job import (--file <path> | --stdin) --workspace <id> [--json]` … 読み込み。`種類 ID 版 結果` のタブ区切りで、種類は `calendar` / `resource` / `job`、結果は `added` / `unchanged`。
- `orb job resource list [--json]` … 1 行 1 リソース（`名前 容量 版` のタブ区切り）。
- `orb job resource set <name> --capacity <n> [--version <n>] [--json]` … 登録と書き換え。`名前 版` を出す。
- `orb job resource delete <name> [--json]`

**登録済みのものを直すときは、`get` で書き出した JSON を直し、stderr に出た版を `--version` に渡して `set` する。** `--version` を省いた `set` は新しい登録になり、同じ ID のものが既にあれば拒否される。`--json` の `get` と `export` は制御 API の結果をそのまま出すので、`set` と `import` には渡せない。

`set`・`dry-run`・`import` には `--workspace <id>` が必須。登録する先を取り違えると、別の workspace でジョブが動き出すため。`current` はアクティブな workspace を指し、呼び出し元と異なる場合があるため、指定すると usage エラー（exit 2）になる。[呼び出し元の workspace](#文脈解決) を特定できる場合はその ID を示し、それ以外は `orb ws list` を案内する。

ファイルを JSON として読めなければ、送らずに usage エラー（exit 2）にする。定義の誤り・版の競合・使われているものの削除は、制御 API の拒否（exit 1）になる。注意は stderr に `warning: 場所: 理由` で出し、終了コードを変えない。無効のジョブの定義を `set` か `dry-run` に渡したときは、[無効のまま](../platform/jobs.md#登録と版)になることを stderr で知らせる。[止めたままのきっかけ](../platform/jobs.md#起動を繰り返したときの停止)があるときも、同じように知らせる。

### job（起動と実行の操作）

操作の意味は [jobs](../platform/jobs.md#運用操作) にある。`<time>` は、UTC オフセットの付いた ISO 8601（`2026-12-23T09:00:00+09:00`）。予定の回を指す `--at` には、元の予定日時（`job plans` の 4 列目）を渡す。人間向けの一覧では、無い値は `-`。

- `orb job run <job> [--param <name>=<value>]... [--workspace <id|current>] [--json]` … ジョブを起動し、実行の ID を出力する。`--param` の値は、[ジョブが宣言した型](../platform/jobs.md#ジョブの項目)に直して渡る。
- `orb job emit <event> [--payload <json> | --file <path> | --stdin] [--workspace <id|current>] [--json]` … [イベント](../platform/jobs.md#できごとによる起動)を workspace へ送る。JSON の付帯情報は、引数・ファイル・標準入力のどれか 1 つで渡す。定義で使えない名前は、送らずに usage エラー（exit 2）にし、使える文字を示す。1 行 1 きっかけ（`jobId triggerId 結果 runId 理由` のタブ区切り）で、結果の語は [`job_emit`](api.md#ジョブの起動と実行の動詞) と同じ。イベントを待つきっかけが無ければ stderr で知らせ、exit 0。
- `orb job plans [<job>] [--workspace <id|current>] [--days <n>] [--json]` … 先の予定。1 行 1 回（`workspaceId jobId triggerId 元の予定日時 起動日時 状態` のタブ区切り）。`<job>` と `--workspace` を省くと、すべての workspace。件数の上限を超えて省いた回があるときは、stderr で知らせる。
- `orb job hold|release|skip <job> --trigger <id> --at <time> [--workspace <id|current>] [--json]` … 予定の回を、保留・解除・スキップする。スキップの取り消しも `release` で行う。
- `orb job hold|release|skip <run> --step <id> [--json]` … 実行のステップを、保留・解除・スキップする。予定の回の指定と一緒には使えない。
- `orb job reschedule <job> --trigger <id> --at <time> --to <time> [--workspace <id|current>] [--json]` … 予定の回の起動日時を変える。
- `orb job run-now <job> --trigger <id> --at <time> [--workspace <id|current>] [--json]` … 予定の回を先行起動し、実行の ID を出力する。
- `orb job force-succeed <run> --step <id> [--json]` … ステップを強制正常にする。
- `orb job rerun <run> [--step <id>]... [--json]` … 途中からやり直す。`--step` を省くと、失敗（`allowFailure` のステップの失敗を除く）か中断で終わったすべてのステップから。
- `orb job cancel <run> [--json]` … 実行の中断を求める。止まるまでは待たない。
- `orb job cancel-waiting <job> [--workspace <id|current>] [--json]` … ジョブの、[まだ始まっていない実行をまとめて中断する](../platform/jobs.md#待っている実行のまとめ取り消し)。
- `orb job runs [<job>] [--workspace <id|current>] [--before <cursor>] [--limit <n>] [--json]` … 実行の一覧。1 行 1 実行（`runId workspaceId jobId 状態 きっかけ 受け付け 開始 終了 待ちの理由 理由` のタブ区切り）。`<job>` と `--workspace` を省くと、すべての workspace。待ちの理由は、前の実行の終わりなら `previousRun`、リソースの空きならリソースの名前で、ステップが待っていれば先頭に `<ステップ>:` が付く。続きを読む `--before` の値と、まだ始まっていない実行の数は、stderr で知らせる。
- `orb job show <run> [--full] [--json]` … 実行の詳細。`名前: 値` の行の後に、ステップの表（`stepId 状態 付けた操作 終了コード 呼んだ実行 理由` のタブ区切り）が続く。`waitingRunCount` は、同じジョブの、まだ始まっていない実行の数。`worktree`・`worktreeBranch`・`worktreeState`・`worktreeNote` は、[専用の worktree](../platform/jobs.md#専用の-worktree) の場所・ブランチ・状態・覚え書き。起動のときに渡した値は `params` に、きっかけの付帯情報は `payload` に、それぞれの大きさは `paramsBytes` と `payloadBytes` に出す。16384 バイトを超えるものは、大きさだけを出して、省いたことを stderr で知らせる。`--full` を付ければ、大きさによらず出す。
- `orb job wait <run> [--timeout-ms <ms>] [--json]` … 実行が、終わるか、確認待ちになるまで待ち、`状態 理由` を出力する。失敗か中断で終わった実行に理由が無ければ、その原因になったステップの理由を、`<ステップ>: <理由>` の形で出す。[`allowFailure`](../platform/jobs.md#ステップの項目) のステップの失敗は、原因ではないので出さない。既定 timeout は 1 時間。実行が成功したときだけ、終了コードが 0 になる（[終了コード](#終了コードエラー)）。
- `orb job log <run> [--step <id> [--attempt <n>]] [--tail-bytes <n>] [--json]` … ステップを動かした記録を、古い順に出力する。記録ごとに、`==` で始まる見出し（ステップ・番号・結果・終了コード・開始・終了・理由）の後に、`-- stdout` と `-- stderr` に分けて、出力をそのまま書く。先頭を省いた出力には `(tail)` を付ける。
- `orb job open-conversation <run> [--step <id>] [--json]` … [ジョブの会話](../platform/jobs.md#会話を開く)のタブを選び、タブの ID を出力する。タブが無ければ作る。Orbe を前面には出さない。

### 待機

- `orb wait [<tab>] [--kind <kind>]... [--value <value>] [--after <seq>] [--timeout-ms <ms>] [--json]` … 状態変化イベントを待つ低水準の口。`--kind` は繰り返せ、省略は全 kind。`--value` は kind 固有値の一致（`--kind agent_state --value done` 等）。`--after` は「この seq より後」（0 以上）で、既に済んだ一致があれば待たずに返る。既定 timeout は 30 秒。

`<tab>` を省略すると**全タブ**を監視する。tab 系コマンドと違い `ORBE_TAB` に落ちない——`wait` は tab ドメインの外にあるトップレベル動詞であり、タブ内で走らせたスクリプトが黙って自タブだけを見る形になると、同じコマンドが環境によって違う意味になるため。自タブを待つなら `orb wait $ORBE_TAB` と明示する。

`--after` に渡す seq は `orb tab list --json` や書き込み系の `--json` 応答から取る（[api](api.md)）。`tab send --json` の `seq` を `wait --after` に渡せば、送信と待機の隙間に済んだ変化を取りこぼさず、前ターンの古いイベントも掴まない。エージェントに問うて答えを待つだけなら `agent prompt` が seq を隠して同じことをする。

kind の語彙と値域の検証は control が持つ（未知 kind は CLI を素通りして control が弾く）。人間向け出力行は `kind\ttab\tvalue` で、`value` の中の制御文字は空白に置き換える。`agent_state` のイベントは状態語に加えて遷移時点の文言と session id を運び、`--json` でそのまま読める。

### 共通

各サブコマンドは対応する [制御 API](api.md) メソッドへそのまま乗る。`--json` は全サブコマンドで効き、control の result をそのまま出す——成功応答に載る `seq`（[api](api.md)）もそのまま出る（例外は 3 つ——`config get` は `config_list` から抽出した 1 行で `seq` を持たない、`session closed` は `session_log` と `list_tabs` から CLI が組む派生ビューで `seq` を持たない、`tab list` は `--workspace` で絞った後の `{"tabs":[…], "seq": N}`〔絞るのは control〕）。write が採番した id（`ws new` の workspaceId・`tab new` の tabId）は人間向け出力にも載るが、書式が割れずに読めるのは `--json` だけ。`--help`（`-h` も同じ）は全階層で効き、固有 usage を持つのは `config set` だけで、他はドメインの usage を出す。workspace の `<id>` は `orb ws list` の id（[workspace の ID](../platform/workspace.md#workspace-の-id)。UUID の文字列で、大文字小文字を問わない。前方一致の省略は受けない）で、CLI は `ws list` と同じ大文字の形にそろえて送る（人向けの出力に出す ID が一覧の id と同じ形になる）。`<id|current>` の `current` はアクティブ WS。UUID でも `current` でもない値（整数を含む）は usage エラー（exit 2）。

値必須フラグ（`--workspace <id>` / `--dir <path>` / `--cmd "…"` / `--text <text>` / `--key <key>` / `--kind <kind>` / `--value <value>` / `--after <seq>` / `--timeout-ms <ms>` / `--file <path>` / `--plugin <name>` / `--version <n>` / `--days <n>` / `--capacity <n>` / `--param <name>=<value>` / `--trigger <id>` / `--at <time>` / `--to <time>` / `--step <id>` / `--before <cursor>` / `--limit <n>` / `--attempt <n>` / `--tail-bytes <n>` / `--payload <json>`）の値は `-` 始まりも空（空白だけの形も含む）も取らない（usage エラー、exit 2）。`orb tab new --dir "$DIR" --cmd "$CMD"` の `$DIR` が空になる形が両方ここで落ちる——引用符が無ければトークンごと消えて `--cmd` が cwd に化け、引用符があれば空文字が今いる場所に解決されてしまうため。
`<path>` を取る 5 つの入口（`ws new` / `tab new` / `agent spawn` / `agent resume` の `--dir` と、`ws dir` の位置引数）は相対パスも受け、`orb` が呼び出し元の cwd を基準に絶対パスへ直して送る（`.` は今いる場所。`-` 始まりのディレクトリは `./-foo` の形で渡す）。`orb` が直すのは、制御 API が呼び出し元の cwd を知らず、絶対パスしか受けないため（[api](api.md#引数の照らし)）。`~` 始まりも `orb` がホームへ展開する（引用符の中の `~` はシェルが展開しない）。フォルダが実在するかを確かめるのは制御 API で、実在しないパスと、ファイルを指すパスは拒否される（exit 1。タブも workspace も作らず、root も変えない）。`--file` のパスも、`orb` が同じ規則で解決する。`<absPath>` と書く harness のパスは、相対パスも `~` 始まりも受けない。

`tab send`・`agent prompt`・`agent spawn` の `--stdin` は、`-` で始まるテキストや空白・改行だけのテキストも受け付ける。これらのコマンドでは、0 バイトの標準入力は usage エラー（exit 2）となる。

## 文脈解決

`orb` と `orbe-mcp` は、接続先の `control.sock` を次の優先順で決める。接続先のディレクトリは作成しない。

1. `ORBE_STATE_DIR` が非空なら、その直下の `control.sock`
2. 親の Orbe が渡した `ORBE_SOCK` が非空なら、そのパス
3. [ビルドチャネル](../platform/channel.md)に対応する Application Support 内の既定パス

タブ番号や workspace の ID は、別のインスタンスでも同じ値を取り得る。`ORBE_TAB` と `ORBE_JOB_WORKSPACE` は、`ORBE_SOCK` が非空で、接続先と同じソケットを指すときに限り有効になる。別インスタンスを指定する場合は、親を識別する `ORBE_SOCK` を維持し、`ORBE_STATE_DIR` に宛先のディレクトリを指定する。

親の Orbe は、[自身が公開し、現在も所有するソケット](api.md#トランスポート)のパスだけを子プロセスに `ORBE_SOCK` として渡す。公開の失敗、待受の失敗・停止、ソケットの差し替え、別名の参照先の変更があれば渡さない。親との照合には、`orb`・`orbe-mcp` の起動時に `ORBE_SOCK` が指すソケットを使う。起動前にそのパスを別のインスタンスへ付け替えた場合、照合対象も付け替え先になる。

`ORBE_STATE_DIR` の先頭の `~/` は[保存先](../platform/persistence.md)と同じくホームディレクトリに展開する。相対パスは作業ディレクトリを基準とする。ソケットが未作成でも、実在する部分のシンボリックリンクと `..` はファイルシステム上の順序で解決する。ただし、存在しないディレクトリに続く `..` で探索を止め、親との照合のためにその手前のリンクまで遡らない。通常ファイルの下を通る経路では親との一致を認めない。

両クライアントは起動時に接続先の実体パスを確定する。[長さの上限](api.md#トランスポート)に収まる場合は実体パスで接続し、上限を超える場合は同じ実体を指す短い別名で接続する。別名は、明示した接続先、`..` までを解決してその後の別名を残したパス、同じ実体を指す `ORBE_SOCK` の順に選ぶ。

要求のたびに、[接続先のソケットと所有プロセス ID を照合する](api.md#トランスポート)。短い別名で接続する場合は、所有プロセス ID の記録を必須とする。記録を読み取れない場合は、接続方法によらず中止する。最初に確認した state ディレクトリの実体は、1 回の `orb` 実行または 1 つの MCP セッションの全要求で共有する。同じ state ディレクトリで開き直した Orbe には届き、別の実体に替わった state ディレクトリの Orbe には送信しない。照合に失敗した場合は送信を中止する。`orb` は終了コード 1 で終了し、`orbe-mcp` はそのツール呼び出しにエラーを返す。

コマンドごとの対象の決め方は次のとおり。

- `orb tab close`・`text`・`send`・`key` は、明示したタブ ID を優先し、省略時は `ORBE_TAB` を使う。どちらもなければ `no tab in context`（exit 2）。
- `orb job` で `<job>` を指定する操作と `export`・`emit` は、`--workspace`、`ORBE_TAB` のタブが属する workspace、`ORBE_JOB_WORKSPACE` の順で対象を決める。どれもなければ `no workspace in context`（exit 2）。
- `config`・`ws`・`harness`・`calendar` はインスタンスまたは workspace 単位の操作で、`ORBE_TAB` を参照しない。

別インスタンス宛ての場合や `ORBE_SOCK` が未設定・空の場合、対象の省略によるこれらのエラーは接続前に返す。

Orbe は [ジョブのコマンドや会話](../platform/jobs.md#起動の内容)に `ORBE_JOB_WORKSPACE` を渡す。端末タブには渡さない。この変数が有効なとき、`orb` と `orbe-mcp` は要求に [`fromJob: true`](api.md#ジョブからの要求) を付ける。その要求で開いたタブは[タブ行の右端](../chrome/chrome.md#ジョブのタブ)に並ぶ。

## 終了コード・エラー

- 成功=0、usage エラー（未知 key・引数不足・非数値 id・対象欠如等でクライアントが弾く）=2、RPC/接続エラー=1、`session restore` で 1 つでも `unknown` があった=1（打ち間違いを黙って通さない）、`harness plugin register` で登録できない項目が 1 つでもあった=1、登録する項目の指定が要る=2（何も登録していない）、`agent prompt` がエージェントの入力待ち（`waiting`）で止まった=3、同じくセッションの終了か、codex・agy が終了・一時停止でシェルに戻ったこと（`clear`）で止まった=4、ターンの失敗（API エラー・利用上限。codex・agy のタブだけが[知らせる](api.md#イベントと履歴seq)）で止まった=5、`job wait` で実行が確認待ちになった=3、失敗・中断・見送りで終わった=4、`job dry-run` で定義に誤りがあった=1（`dry-run … && set …` が進むのを止める）、`job emit` で、止めてあるか `when` の計算の誤りのために起動しなかったきっかけがあった=1、`wait` / `agent prompt` / `agent spawn` / `agent resume` / `job wait` の時間切れ=124。
- 時間切れに専用コードを与えるのは、待っていたイベントが来ていないのに `orb wait … && 次の処理` が進むのを止めるため——この CLI は成功していないのに 0 を返さない。124 は `timeout(1)` の慣習で、Orbe の文書を読まなくても意味が通る。時間切れは `--json` なら結果を stdout に出すが、それ以外では stdout に何も書かない（`text=$(orb wait …)` が偽のイベントを掴まないため）。`agent prompt` の 3 / 4 / 5 も同じ理由で非 0——答えは返っていないので `&& 次の処理` を進めない。3 つを分けるのは対処が違うため（3 は答えを送る、4 は起こし直す、5 は同じ会話でもう一度頼める）。codex・agy がシェルに戻った 4 では、先に `orb tab text` で画面を確かめる。一時停止なら `fg` で戻し、終了ならそのタブのシェルで CLI の再開コマンド（codex は `codex --no-daemon resume <id>`、agy は `agy --conversation <id>`）を実行する。`agent resume` は、会話 ID が残るそのタブを返すだけで、CLI を起こさない（[api](api.md)）。`job wait` の 3 / 4 も、3 は答えれば続きが進み、4 はやり直しが要る。
- Orbe 未起動や Orbe 外（socket 不達）は、クラッシュせず構造化メッセージ＋非 0 終了（`--json` 時は `{"error":{code,message}}`）。待っている間に Orbe が終了したときや、要求か応答が[大きさの上限](api.md#トランスポート)を超えたときなど、応答が届く前に接続が切れたときも同じ。
- control の error は code/message をそのまま出す（値域外・不正 enum・未知/消せない workspace・未知 tab 等は control 側が弾く）。未知 key・型不一致はクライアントが `config_list` を SSOT に事前に弾く。

## 配布・PATH

ビルド成果物を `build-app.sh` が `.app/Contents/Resources/bin/orb` へ同梱し、ad-hoc 署名に含める。タブが materialize 開始時にこの bin dir をタブの `PATH` の先頭へ前置する（`ORBE_SOCK`/`ORBE_TAB`/`ORBE_REPORT_BIN` 注入と同じ機構）。CLI は GUI 本体と別名なので、**GUI 本体のディレクトリが PATH のどこに載っていても、`orb` は同梱 CLI に解決する**。ハーネスの会話の CLI とジョブのコマンド・監視コマンドでも、同じディレクトリを `PATH` の先頭に追加する。`ORBE_SOCK` の受け渡しと接続先は[文脈解決](#文脈解決)の規則に従う（`ORBE_TAB` は渡さない → [notify](../agent/notify.md#tab-identityenv-で運ぶ)）。global install や symlink は行わない。

`.app` で起動した Orbe は、GUI 本体のディレクトリをタブの PATH に載せない。`orb` の打ち間違いの `orbe` が GUI 本体に解決され、2 つ目の Orbe の起動になるのを防ぐため。載る経路は 2 つあり、どちらも断つ。libghostty のシェル統合が足す分は Orbe の既定で止める（[config](../platform/config.md)）。別の Orbe のタブから起動した Orbe が継ぐ分は起動時に外す（[notify](../agent/notify.md#tab-identityenv-で運ぶ)）。利用者が `~/.config/ghostty` で `shell-integration-features` を `no-path` なしに指定した場合は載るが、`orbe` と打っても、起動中の Orbe が前面に出るだけで済む（[state ディレクトリの専有](../platform/persistence.md#state-ディレクトリの専有)）。

実体は `Sources/orbe-cli/`。設定適用の共有経路は設定パレットと共用する（[settings](../palette/settings.md)）。
