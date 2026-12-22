---
title: Orbe CLI（orb）
description: タブ内・外から Orbe 自身の設定/ワークスペース/タブ/エージェント/タスク/自動化/ボードのウィジェット/セッション/ハーネスの拡張と設定を操作する `orb` CLI。config/ws/tab/agent（spawn・resume・prompt）/task/automation/board/session/harness/wait サブコマンド・socket 文脈解決・終了コード契約
updated: 2026-12-22
---

# Orbe CLI（`orb`）

ユーザー/AI がタブ内・外から Orbe 自身を構成・操作する CLI。[制御 API](api.md) の control.sock を直に叩く薄い socket クライアント（GhosttyKit/AppKit 非依存・Foundation のみ）。**PATH 上のコマンド名は `orb`**——`.app` の GUI 実行体 `Orbe` と別名にしてあるのは、大文字小文字を区別しないファイルシステムでは `orbe` と `Orbe` が同じ名前になり、GUI 本体のディレクトリが PATH にあると、どちらが動くかが PATH の並びで決まってしまうため。設定変更は GUI 設定パレット（[settings](../palette/settings.md)）と同一の適用経路を control 越しに使う。

## サーフェス

### 設定・ワークスペース（インスタンス/WS 単位。タブ非依存）

- `orb config list [--workspace [<id|current>]] [--json]` … 設定の現在値・scope・domain。
- `orb config get <key> [--workspace [<id|current>]] [--json]` … 単一設定（クライアントが list から抽出）。
- `orb config set <key> <value> [--workspace [<id|current>]]` … 設定適用。`key` は設定パレットと同じ安定 kebab key。値型は key ごと（数値〔`harness-fallback-threshold`（`100` / `95` / `90` / `85`）を含む〕／真偽〔`true/false/on/off/1/0`〕／文字列〔`default-agent`・`harness-approval-policy`（`ask` / `auto` / `never`）・`harness-fallback-overage`（`never` / `after-plan`）・`agent-command-{claude,codex,agy}`・`harness-adapter-command-{claude,codex,agy}` を含む〕／map〔`agent-state-icons`・カスタム音源の 2 件。CLI からは設定できず、設定パレットから入れる。`unset` は効く〕）。全設定が `--workspace` で上書き可。正規化される設定（起動コマンドの前後 ASCII スペース除去）は control が返した正規化後の値を出力する。
- `orb config unset <key> [--workspace [<id|current>]]` … 上書きを解除して継承へ戻す。`--workspace` 省略は global 明示値の除去、指定はその WS 上書きの解除。
  - `--workspace` の値: フラグのみ＝アクティブ WS、`<id|current>` 指定＝**その WS**（非アクティブ可）。無指定は `set`/`unset` が global を書き、`list`/`get` はアクティブ WS の上書きを重ねた実効値を読む。
  - フラグを取り切った残余が位置引数の席に収まらなければ usage エラー（exit 2）。`--workspace=<id>`（= 区切り）・綴り誤り・2 個目の `--workspace`・席から溢れたトークン（`config set <key> <value> <余り>`）はここで落ちる——黙って捨てると exit 0 のまま指定と違う WS を触ることになる。`-` 始まりを値として通す席は `config set <key> <value>` の `<value>` だけで（`config set font-size -1`）、`<key>` の席は通さない。
- `orb ws list [--json]` / `ws new <name> [--dir <path>]` / `ws rename <id|current> <name>` / `ws dir <id|current> <path>` / `ws switch <id>` / `ws rm <id|current>`
  - `--workspace` は取らない（対象は位置引数の `<id|current>`）。フラグを取り切った残余が位置引数の席に収まらなければ usage エラー（exit 2）。位置引数（`<name>`・`<id|current>`・`<path>`）はいずれも `-` 始まりを取らないので、tab と同じく**位置引数の席にも例外を設けない**。黙って捨てると `ws new <name> --dir=<path>` も `ws new <name> <path>`（`--dir` の書き忘れ）も、既定 root の workspace を exit 0 で作ってしまう。
  - `ws list` の人間向けの列は `id 名前 root`（アクティブに `*`）で、`hasBoard` などほかの値は `--json` にだけ出る。

### tab（タブ操作）

タブ内は `ORBE_TAB` を現タブ既定に、外部は明示ターゲット必須。

- `orb tab list [--workspace <id|current>] [--json]` … タブ一覧（`--json` は `list_tabs` の結果を透過出力し `tabId`/`workspaceId`/`workspaceName`/`kind`/`title`/`cwd`/`agentState`/`agentSessionId`/`active` を含む。`kind` は `--json` にだけ出力し、人間向けの TSV 列は `tabId`・`ws:<workspaceId>`・`title`・`cwd`・`agentState` で構成し、接続済みハーネスタブの `agentState` も同じ列へ出力する）。`--workspace` は `list_tabs` の `workspaceId` に乗り、今の workspace に無い ID は control が断る（exit 1）。人間向けの `*` は「前面 workspace で選択中」のタブ 1 枚に付く——`active` は背景 workspace でも true になりうる（ボードを選んでいる workspace ではどのタブも false）ので、前面かは workspace 一覧と合わせて判定する。前面 workspace が[ボード](../chrome/board.md)を選んでいれば、どのタブにも付かない。
- `orb tab new [--workspace <id|current>] [--dir <path>] [--cmd "…"]` … 新タブを開く。新 tabId を返す。
- `orb tab close [<tab>]` … GUI の Cmd+W と同一（アクティブ WS の最後のタブを閉じても、ボードを持てばボード、持たなければ 0 タブの空状態で残す）。
- `orb tab focus <tab>` … 別 WS なら activate 込み。位置引数必須。
- `orb tab text [<tab>] [--scrollback] [--json]` … 画面テキスト。`--scrollback` で履歴全体、既定は可視範囲。人間向け出力は**捕捉した画面をそのまま**書き、末尾改行を足さない——整形された報告ではなく中身なので、`orb tab text > snapshot.txt` が画面を再現できる必要がある。
- `orb tab send [<tab>] (--text <text> | --stdin)` … ペースト相当でテキストを送る。**enter は押さない**（実行は `tab key --key enter` が担う。送信と実行を分けるのは、送った内容を確かめてから走らせられるようにするため）。`--text` と `--stdin` はちょうど一方が必須で、`--stdin` を明示必須にしたのは、引数を書き損じたときに CLI が黙って標準入力を待って固まらないため。
- `orb tab key [<tab>] --key <key>` … 名前付きキー 1 打。キー名の語彙は control が持ち、CLI は弾かない（`--help` の一覧は人が読むための写しで、ドリフトはテストが落とす）。
  - `--workspace` を取るのは `tab list` と `tab new` だけ（値必須。bare は usage エラー）。他の tab コマンドは取らない。
  - フラグを取り切った残余が位置引数の席に収まらなければ usage エラー（exit 2）。tab の id は常に正なので、config 系と違い**位置引数の席にも例外を設けない**（先頭から検査する）。黙って捨てると `ORBE_TAB` 既定へ落ち、`tab close` では指定と無関係な現タブが exit 0 のまま消えてしまう。`tab new <path>`（`--dir` の書き忘れ）はアクティブ WS の既定 cwd にタブを開く。

### エージェント（起動・再開・対話）

- `orb agent list [--workspace <id|current>] [--json]` … 指定 workspace（省略はアクティブ WS）で利用可能な外部エージェント CLI（`claude` / `codex` / `agy`。PATH 検出 ∪ 実効カスタム起動コマンド）。人間向け出力は、既定起動が `command\tpath`、カスタム起動コマンド設定時が `command\t<path または ->\t<launchCommand>`。利用可能ゼロはエラーではなく空の結果。
- `orb agent spawn [<agent>] [--text <text> | --stdin] [--workspace <id|current>] [--dir <path>] [--timeout-ms <ms>] [--json]` … 新しい端末タブで外部 CLI エージェントを起こし、**準備できるまで待つ**（外部 CLI 限定）。`<agent>` 省略は**対象 workspace の**実効 `default-agent` から外部 CLI を解決する（`default-agent` が `"harness"` のときは利用可能な外部 CLI の先頭へフォールバックし、明示的な `"harness"` 指定は `-32602` で拒否する）。`--text` / `--stdin` は会話の最初の入力（`spawn_agent` の `prompt`）で、どちらも省けるが、両方は渡せない（値の規則は `tab send` と同じ）。入力を添えた起動では agent がすぐその入力に取り掛かるので、`ready` は agent によらず偽で、続けて `agent prompt` を送らない。結果は `orb wait <tab> --kind agent_state --kind tab_closed --after <seq> --json` で待つ。`<seq>` は `agent spawn --json` の応答から取り、最初に返る working を読み飛ばして、`agent_state` の done / waiting / clear か `tab_closed` が出るまで、返った `seq` を次の `--after` に渡して繰り返す。時間切れ（exit 124）も `--json` では `seq` を出すので、それを `--after` に渡して待ち直す。長い作業では `--timeout-ms` を明示する（手順の正本は [api](api.md) の `spawn_agent`）。
- `orb agent resume <agent> <session-id> [--workspace <id|current>] [--dir <path>] [--timeout-ms <ms>] [--json]` … 既存セッションを継いで起こす（外部 CLI 限定）。`<session-id>` の出所は `orb tab list --json` の `agentSessionId`。
- `orb agent prompt <tab> (--text <text> | --stdin) [--timeout-ms <ms>] [--json]` … エージェントに問うて答えを待つ。テキストを送って enter を押し、その後に初めてターンが止まった状態で返る。`<tab>` は必須で `ORBE_TAB` に落ちない（自タブのエージェントに問う形は無い）。`--text` / `--stdin` の規則は `tab send` と同じ。

いずれも外部 CLI の GUI 起動（⌘⇧A / ⌘⇧C）と**同じ端末タブ生成経路**を通る（`harness` の起動は対象外）。CLI と GUI で起動のされ方が割れると、その差は「GUI からは動くが CLI からは動かない」という遠い形で出るため、経路を分けない。

`--workspace` でその workspace にタブを開けるが、**前面化はしない**——見ている画面を CLI が勝手に奪わないため。前面化は `orb tab focus` が明示的に担う。開いたタブは前面化を待たずに `tab text` / `tab send` / `tab key` が効く。

`spawn` も `resume` も、対象 workspace にカスタム起動コマンドが設定されていればそれを `/bin/sh -c` で実行し、未設定なら解決済みの絶対パスを起動する。`resume` はエージェント自身の再開コマンド形で、起床の時点で所属 workspace の実効カスタム起動コマンドまたは注入 PATH から解決する（永続復元の resume と同じ形）。どちらも既定で「準備できた」（起動後の最初の `idle` 報告）まで待つ——待てるのは起動時に報告する agent（claude）だけで、報告しない agent（codex / agy）は待たず即返る。人間向け出力は準備できたときだけ行末に ` ready (session <id>)` を添え、`--json` は `ready` / `agentSessionId` / `timedOut` で区別できる（[api](api.md)）。既定 timeout は 30 秒で、時間切れは exit 124 だがタブは開いている（`--json` は tabId を含む result を stdout に出し、人間向けは spawned 行を stdout・`timed out` を stderr に書く）。

`prompt` は「入力欄が空いている状態にだけ届く」動詞で、対象が `working` / `waiting` なら何も送らずエラー（exit 1）——`waiting` へのテキスト送信は承認の確定になるため。waiting への応答は `tab key` で行う。既定 timeout は 1 時間。人間向け stdout は**答えの文言だけ**（`done` の最終応答・`waiting` の質問文。無ければ空）で、`answer=$(orb agent prompt …)` の形で受けられる。止まった状態は終了コードで伝える（下記）。

### task（タスク一覧）

人と agent が共有する[タスク](../platform/tasks.md)一覧を読み書きする。

- `orb task list [--workspace <id|current>] [--json]` … 作成の新しい順（同時刻は ID の大きい方が先）に 1 行 1 タスク（`id status priority due workspace title 待ちの理由 結び付き worktree` のタブ区切り。worktree はパス。結び付きは `issue:owner/name#221,pr:owner/name#214` の形で先頭が主。無い値は `-`。制御文字は `session log` と同じく空白に置き換える）。`--workspace` でその workspace のタスクだけ。
- `orb task add <title> [--status <s>] [--priority <p>] [--due <YYYY-MM-DD>] [--workspace <id|current> | --no-workspace] [--waiting <reason>] [--description <text>] [--issue <owner/name#N>]... [--pr <owner/name#N>]... [--worktree <path>] [--json]` … 足し、新しい ID だけを出す（`id=$(orb task add …)` で受けられる）。
- `orb task set <id> [--title <t>] [--status <s>] [--priority <p>] [--due <date> | --no-due] [--workspace <id|current> | --no-workspace] [--waiting <reason> | --no-waiting] [--description <text> | --no-description] [--issue <owner/name#N>]... [--pr <owner/name#N>]... [--no-links] [--worktree <path> | --no-worktree] [--json]` … 渡した項目だけを変える。`--no-*` は値を外す。完了は `--status done`（待ちは外れる）。変更フラグが 1 つも無い、または `--x` と `--no-x` を同時に渡すと usage エラー（exit 2）。
- `--issue` / `--pr` は GitHub の Issue・PR を結び付ける（くり返し可）。**引数に現れた順を保ち、先頭が主**になる。`set` では渡した結び付きで丸ごと置き換え、`--no-links` で全部外す（`--issue` / `--pr` と同時なら usage エラー）。1 つの Issue・PR は 1 つのタスクにだけ付き、ほかのタスクに付いているものは拒否される（[タスク](../platform/tasks.md)）。`owner/name#N` は最後の `#` で割り、後ろが正の整数でなければ usage エラー（exit 2）。`owner/name` の形は control が確かめる。
- `--worktree` はタスクに作業の場所を付ける（`orb task set 12 --worktree .`）。**相対パスは呼び出し元の作業ディレクトリから解いて**絶対パスで送り、control が実在するディレクトリか確かめて、それを含む worktree のルートに揃える（worktree の中のどこで打ってもルートが付く）。1 つの worktree は 1 つのタスクにだけ付き、ほかのタスクが持つ worktree は相手の ID を添えて拒否される。`set --no-worktree` で外す。
- `orb task condition <id> (--condition <text> --check <command> --every <minutes> --deadline <date-time> | --no-condition) [--json]` … 待っているタスクに解ける条件を付ける（`set_wait_condition`。[待ちの条件](../platform/tasks.md)。説明・確認のコマンド・間隔〔分〕・期限）。条件を付ける口はこれだけ（`add` / `set` は受けない）。4 つは揃えて渡し、欠ければ usage エラー（exit 2）。`--every` は整数でなければ usage エラー。期限は ISO 8601 の日時をそのまま送り、読むのは control（時差の無い形は Mac のタイムゾーンの時刻）。値の規則は control が確かめる。待っていないタスクには先に `set --waiting` で待ちにする。`--no-condition` は条件だけを外す（待ちは残る。`--condition` と同時か、どちらも無ければ usage エラー）。呼び出し元タブ（`ORBE_TAB`）を要求の封筒で control へ伝え、条件にタブの作業ディレクトリと、タブで作業中の agent の会話が入る。TSV の一覧は変えない（条件と経過は `--json` で見える）。
- `orb task rm <id> [--json]`

**`add` で `--workspace` を省くと、呼び出し元タブ（`ORBE_TAB`）の workspace に付く**——タブの外なら「なし」。`tab new` / `agent spawn` の省略が前面の workspace に落ちるのと違うのは、タブ内の agent が背景で足したタスクを、人が見ている別の workspace に付けないため。同じ理由で、`--workspace current` は**前面の** workspace であって自分のタブの workspace ではない。`add` は `ORBE_TAB` を要求の封筒で control へ伝え、タブ内の agent が足したタスクにはその agent の名前が追加者として残る。

ステータスと優先度の語彙と日付の妥当性は control が持ち、CLI は素通しする（`--help` の一覧は人が読むための写し）。詳細の `-` 始まりや空文字は値必須フラグの規約で渡せず、詳細を外すのは `--no-description`。

### automation（自動化）

[自動化](../platform/automation.md)を作り・直し・回し・結果を読む。各サブコマンドは同名の制御 API の動詞へそのまま乗る（`runs` は `list_automation_runs`）。

- `orb automation list [--json]` … ID 順に 1 行 1 自動化（`id 状態 名前 予定 次の時刻 前回` のタブ区切り）。状態は `active` / `paused` / `running`（どれかのノードが走っていれば `running`）/ `unreadable`（[定義を読めない自動化](../platform/automation.md#保存)）。予定は次に来るノードの予定（`every 30m` / `cron 0 9 * * 1-5`。cron 式は定義のまま）で、ほかに予定のあるノードがあれば ` +N`、予定のあるノードが無ければ `manual`。次の時刻はノードのうち最も早いもの。前回はノードごとの最新の回（`lastRun`）のうち最も新しいもの（同時刻は記録の ID の大きい方。ボードの並びと同じ）だけから組み、定義は見ない——`<開始> <鍵> failed: <理由>`、[不明な記録](../platform/automation.md#回の記録)なら `<開始> <鍵>: unreadable record (succeeded|failed)`、または `<開始> <鍵>: ` に、取得は `12 fetched, 3 new`〔読めた項目・新しい項目〕、処理は `12 in, 4 out`、判定は `2 proposed`、報告は `reported` か `nothing to report`、副作用は `command exited 0`、仕事は `agent exited 0` を続ける。無い値は `-`。ノードごとの状態は `--json`、過去の回は `runs` で読む。制御文字の扱いは `task list` と同じ）。
- `orb automation proposals [<id>] [--json]` … 覚えている候補を 1 行 1 つ（`id 状態 自動化の id 期限 タイトル リンク`）。`<id>` でその自動化が出した分（棚の分）だけ。
- `orb automation set [<id> --version <n>] [--json]` … 標準入力の JSON（MCP の `set_automation` の `definition` と同じ形の `name`・`notify`・`workspace`・`nodes`）を `definition` に入れて送り、`<id>` が無ければ作って新しい ID だけを出し、あれば `--version`（読んだ版）を添えて丸ごと置き換える。`orb automation list --json` の `definition` と `version` を取り出して直し、そのまま流す往復がつながる。`<id>` があって `--version` が無い・`<id>` が無いのに `--version` がある・`--version` が正の整数でないのは、標準入力を読む前に usage エラー（exit 2）。定義をフラグに割らないのは、ノードがコマンドか agent かで項目が入れ子になり、検証が CLI と control の 2 か所に割れるため。標準入力が空・JSON オブジェクトでないは usage エラー（exit 2）、定義の検証は control が持つ（違反は exit 1）。
- `orb automation runs <id> [--node <key>] [--before <recordId>] [--limit <n>] [--json]` … `list_automation_runs` に乗り、回の記録を新しい順に 1 行 1 回（`記録の ID 回の要約`。要約は `list` の「前回」と同じ語）で出す。続きがあれば最後に `next <recordId>` の行を出し、その値を `--before` に渡すと続きが出る。`--before`・`--limit` が正の整数でないのは usage エラー（exit 2）。
- `orb automation run <id> [--node <key>] [--json]` … `--node` のノードまで流す（省けば終わりのノードすべてまで。止めた自動化も受ける）。回の終わりを待たずに返る。`--node` の値の欠けは usage エラー。
- `orb automation try (<id> | [<id> --version <n>] --definition) [--from <key>]... [--to <key>]... [--rows <path>] [--limit <n>] [--json]` … [試走](../platform/automation.md#試走)を始め、写すのを待たずに返る（人向けの出力は試走の ID だけ。`trial` に渡す）。`--definition` は標準入力の JSON（`set` と同じ形）を書く前の定義として試す——`<id>` が無ければ新しい定義、あれば `--version`（読んだ版）からの書き換え。`set` に流すのと同じ JSON を、書く前に `try` に流して確かめられる。`--from`・`--to` は繰り返して並べる。`--rows` はファイルの 1 行 1 JSON オブジェクト（空行は飛ばす）を入口に与える行にする。`<id>` も `--definition` も無い・`<id>` を直す `--definition` に `--version` が無い・`--version` が `<id>` と `--definition` の組みでないのは、標準入力を読む前に usage エラー（exit 2）。標準入力が空・JSON オブジェクトでない、`--rows` のファイルが読めない・行が 1 つも無い・JSON オブジェクトでない行は usage エラー（exit 2）、定義・範囲・行の検証は control が持つ（exit 1）。
- `orb automation trial <trialId> [--wait] [--timeout-ms <ms>] [--json]` … 試走を試走の ID で読み、ノードごとに 1 行（`鍵 状態 回 書いた時点の回`）で出す。回は流しの分の最新の回、書いた時点の回は直す試走の書いた時点の分（`atWrite`。何を含むかは [`get_automation_trial`](api.md)）の最新の回で、どちらも `list` の「前回」と同じ語、止めた副作用・仕事は `held N rows`、行を与えた取得は `given N rows`、無ければ `-`。流し切れずに終わった試走は先頭に `failed: <理由>`。中身（下流へ渡す行・候補の案・渡るはずだった行・与えた行）は `--json` で読む。`--wait` で終わりまで待ち（既定 3600000 ms）、時間切れは exit 124。
- `orb automation pause <id> [--node <鍵>] [--json]` / `orb automation resume <id> [--node <鍵>] [--json]` … 自動化を止める・再開する。`--node` でそのノードだけ（規則は `pause_automation`）。`--node` の値の欠けは usage エラー、知らない鍵は `-32004`。`list` の状態の列は自動化の停止だけを言う。
- `orb automation rm <id> [--json]`

`orb automation --help` は、usage の行と、各サブコマンド・フラグが何を呼ぶかの注（往復の `jq` の例・`list`／`runs`／`proposals`／`trial` が人向けに出す 1 行の列・`--rows`・`trial --wait` の 124）に続けて、MCP の自動化の 9 動詞と同じ説明の節（定義・自動化の一覧・回の記録・流し・止める・試走・試走の結果・候補。[api](api.md#mcp-ブリッジ)）と、MCP の説明には長さのために載せない定義の例の節をすべて出す。CLI は MCP が使えないときの口なので、説明を MCP へ案内せず、同じ文を CLI でも届ける。

### board（ボードのウィジェット）

workspace の[ボード](../chrome/board.md)に何を出すかを読み・変える。各サブコマンドは制御 API の `list_board_widgets`・`add_board_widget`・`remove_board_widget` へそのまま乗る。宛先はボードを持つ workspace だけで（`orb ws list --json` の `hasBoard` で分かる）、ほかは exit 1 で断られる。

- `orb board list <id|current> [--json]` / `orb board add <id|current> <kind> [--json]` / `orb board rm <id|current> <kind> [--json]` … どれも結果の並びを 1 行 1 種類で出す（空なら何も出さない）。`<kind>` は今は `automation`（自動化のウィジェット）だけで、知らない種類の検証は control が持つ（exit 1）。workspace は `ws rename` と同じく位置引数——ボードはその workspace の持ち物なので。既にあるものの `add`・無いものの `rm` は何も変えずに exit 0。

### session（閉じたエージェントセッションの記録と復元）

[寿命ログ](../platform/session-log.md)を読み、閉じたまま戻っていないセッションを戻す。全 workspace 横断。

- `orb session log [--since <iso|30m|2h|3d>] [--until <iso>] [--limit <n>] [--session <id>] [--json]` … `session_log` をそのまま。人間向けは 1 行 1 イベント（`ts event command sessionId workspace cwd title origin[/reason]` のタブ区切り。`title` は closed だけが持ち、opened は `-`。各列の制御文字——hook 由来の `title`・`reason` や OSC 7 由来の `cwd` に混じりうるタブ・改行・ESC 等——と、文字の向きを変える制御文字は空白に置き換える。それ以外の書式文字〔ZWJ でつないだ絵文字など〕は残す）。`--since` の相対指定（`<n>m|h|d` のみ）は CLI が ISO へ直してから送る（`--until` は ISO のみ）。切れた分（`truncated`）は stderr で告げる。
- `orb session closed [--since …] [--json]` … 閉じたまま戻っていないセッションを、同じ事故で閉じた群（`gesture` 以外の同じ origin が 5 秒以内に続くもの）にまとめて新しい順に出す。`session_log` と `list_tabs` を突き合わせた派生ビューで、CLI が組む。群の代表時刻は群の最古の `closed` の `ts` で、群の一部を復元しても動かない。`--since` は群をその代表時刻で絞る——群を切る範囲は変えない（範囲が変わると代表時刻が動き、`restore --at` で解けなくなる）。人間向けは群ごとに見出し行（`at`、件数、origin）を出し、続けて 1 行 1 セッション（先頭列を空けた `command sessionId workspace cwd reason` のタブ区切り。`reason` が無ければ `-`。制御文字の扱いは `session log` と同じ）。`--json` は `{groups:[{at, origin, sessions:[event…]}]}`。
- `orb session restore <session-id>... [--json]` / `orb session restore --at <iso> [--json]` … `restore_sessions`。`--at` は `session closed` が出した `at` をそのまま渡し、その `at` を持つ群すべての全員を戻す（受理した ISO はミリ秒付きに正規化してから完全一致で照合する。ミリ秒を省いた値は `.000` として扱う）。id の数が `restore_sessions` の 1 回の上限を超えれば分けて送る。id ごとの status を出し、`unknown` が 1 つでもあれば exit 1。`--workspace` は無い——戻す先はログが決める。

### harness（ハーネスのプラグイン・ロール・優先順・信頼）

ハーネスの拡張カタログと設定 DB を端末から点検・修正する。各サブコマンドは制御 API の `harness_*` 動詞（[api](api.md#ハーネスの拡張と設定の動詞)）へ 1 対 1 で乗る。

- `orb harness status [--workspace <id|current>] [--dir <absPath>] [--json]` … カタログ全体（プラグイン・単発の要素・診断・MCP サーバー名の衝突・リポジトリの信頼・設定 DB の状態）。
- `orb harness plugin list [--workspace <id|current>] [--dir <absPath>] [--json]` … 1 行 1 プラグイン（`名前 由来 状態 有効・無効 上書きの関係 要素数…` のタブ区切り）。カタログに無いプラグインへの DB の設定も、由来の列に `orphaned` / `unknown` を出して末尾に並べる。`orphaned` はユーザー層と対象ディレクトリ（`--dir`、省略時は workspace の rootPath）のリポジトリ層に見当たらないことを示し、他リポジトリや別 worktree での使用は判定しない。DB の設定は名前で全リポジトリに効くため、それらで使っていないことを確かめたうえで `plugin unset` で消せる。
- `orb harness plugin enable|disable|unset <plugin> [--workspace <id|current>] [--json]` … `--workspace` 無しは global を書く。`unset` は workspace の上書きの解除、global では既定（有効）へ戻す。
- `orb harness role list [--workspace <id|current>] [--dir <absPath>] [--json]` … 1 行 1 ロール（実効の優先順と由来を含む）。
- `orb harness priority list [--workspace <id|current>] [--dir <absPath>] [--json]` … 先頭行に全体既定、続けて DB に設定のあるロール（カタログ上の状態 `active` / `inactive` / `unknown` / `orphaned` を含む）。
- `orb harness priority set <cli>:<model>... [--role <name>] [--workspace <id|current>] [--json]` / `orb harness priority set --empty [--role <name>] --workspace <id|current> [--json]` … 優先順を書く（`--role` 無しは全体既定）。候補は最初の `:` で CLI 名とモデル名に分ける。`--empty` は workspace の空の上書きで、`--workspace` を要し候補とは併用できない。
- `orb harness priority unset [--role <name>] [--workspace <id|current>] [--json]` … その scope の設定を消す。`orphaned` のロールの設定も、他リポジトリや別 worktree で使っていないことを確かめたうえでこれで消せる。
- `orb harness trust list [--json]` … `種別 パス 信頼した時刻` のタブ区切り。
- `orb harness trust revoke <absPath> [--kind <git|directory>] [--json]` … 信頼を取り消す。`trust list` のパスも、削除済みのリポジトリのディレクトリも渡せる。取り消したあとも、渡したディレクトリに別種のスコープの信頼がなお効いていれば（`stillTrustedScope`）、人間向け出力にそのスコープと、それを取り消すコマンドを 1 行添える。信頼の付与は設定パレットだけが行い、`orb` からはできない。

`--workspace`（読む・書く設定の workspace）と `--dir`（リポジトリを探すディレクトリ）は独立した 2 軸で、併用できる。`--dir` と `trust revoke` のパスは絶対パスで渡す——相対パス・`~` 始まりは usage エラー（exit 2）。`--dir` の実在と、プラグイン名・ロール名・CLI 名・モデル名・`--kind` の検証は control が持つ（exit 1）。

人間向け出力の各セルは制御文字と文字の向きを変える制御文字を空白に置き換える——未信頼のリポジトリのファイルから読んだ文字列も出るため。一覧（`plugin list` / `role list` / `priority list`）は、読込に欠けがあるかリポジトリが未解決のとき、stderr に `warning: catalog is incomplete (…); results may be partial` を 1 行出す（stdout の列は変えない。`--json` では `incomplete` と `repository.resolved` で分かるので出さない）。

### 待機

- `orb wait [<tab>] [--kind <kind>]... [--value <value>] [--after <seq>] [--timeout-ms <ms>] [--json]` … 状態変化イベントを待つ低水準の口。`--kind` は繰り返せ、省略は全 kind。`--value` は kind 固有値の一致（`--kind agent_state --value done` 等）。`--after` は「この seq より後」（0 以上）で、既に済んだ一致があれば待たずに返る。既定 timeout は 30 秒。

`<tab>` を省略すると**全タブ**を監視する。tab 系コマンドと違い `ORBE_TAB` に落ちない——`wait` は tab ドメインの外にあるトップレベル動詞であり、タブ内で走らせたスクリプトが黙って自タブだけを見る形になると、同じコマンドが環境によって違う意味になるため。自タブを待つなら `orb wait $ORBE_TAB` と明示する。

`--after` に渡す seq は `orb tab list --json` や書き込み系の `--json` 応答から取る（[api](api.md)）。`tab send --json` の `seq` を `wait --after` に渡せば、送信と待機の隙間に済んだ変化を取りこぼさず、前ターンの古いイベントも掴まない。エージェントに問うて答えを待つだけなら `agent prompt` が seq を隠して同じことをする。

kind の語彙と値域の検証は control が持つ（未知 kind は CLI を素通りして control が弾く）。人間向け出力行は `kind\ttab\tvalue`。`agent_state` のイベントは状態語に加えて遷移時点の文言と session id を運び、`--json` でそのまま読める。

### 共通

各サブコマンドは対応する [制御 API](api.md) メソッドへそのまま乗る。`--json` は全サブコマンドで効き、control の result をそのまま出す——成功応答に載る `seq`（[api](api.md)）もそのまま出る（例外は 3 つ——`config get` は `config_list` から抽出した 1 行で `seq` を持たない、`session closed` は `session_log` と `list_tabs` から CLI が組む派生ビューで `seq` を持たない、`tab list` は `--workspace` で絞った後の `{"tabs":[…], "seq": N}`〔絞るのは control〕）。write が採番した id（`ws new` の workspaceId・`tab new` の tabId・`task add` の taskId・`automation set` の automationId）は人間向け出力にも載るが、書式が割れずに読めるのは `--json` だけ。`--help`（`-h` も同じ）は全階層で効き、固有 usage を持つのは `config set` だけで、他はドメインの usage を出す。workspace の `<id>` は `orb ws list` の id（[workspace の ID](../platform/workspace.md#workspace-の-id)。UUID の文字列で、大文字小文字を問わない。前方一致の省略は受けない）で、CLI は `ws list` と同じ大文字の形にそろえて送る（人向けの出力に出す ID が一覧の id と同じ形になる）。`<id|current>` の `current` はアクティブ WS。UUID でも `current` でもない値（整数を含む）は usage エラー（exit 2）。

値必須フラグ（`--workspace <id>` / `--dir <path>` / `--cmd "…"` / `--text <text>` / `--key <key>` / `--kind <kind>` / `--value <value>` / `--after <seq>` / `--timeout-ms <ms>` / task の項目フラグ）の値は `-` 始まりも空（空白だけの形も含む）も取らない（usage エラー、exit 2）。`orb tab new --dir "$DIR" --cmd "$CMD"` の `$DIR` が空になる形が両方ここで落ちる——引用符が無ければトークンごと消えて `--cmd` が cwd に化け、引用符があれば空文字が cwd として通ってしまうため。パスは絶対パスで渡す（`-` 始まりのディレクトリは `./-foo` の形）——相対パスは CLI も control も解決せずそのまま格納するので、利用者のシェルの cwd 基準にはならない（例外は `task` の `--worktree` で、CLI が呼び出し元の cwd から解く）。`~` 始まりを展開するのは workspace のパス（`ws new --dir` / `ws dir`）だけで、`tab new --dir` は展開せずそのまま cwd にする。

この規約が禁じる形のテキスト——`-` 始まり・空・空白だけ——をタブへ送りたいときは `tab send --stdin` を使う（`agent prompt`・`agent spawn` の文面も同じく `--stdin` で渡す）。標準入力は席ではないので規約の対象外で、0 バイトだけを usage エラーにする。`printf '%s' "$PROMPT" | orb tab send --stdin` の `$PROMPT` 未設定が 0 バイトとして現れる形は規約が守ろうとしているものと同じだが、ファイルや heredoc の中身が空白・改行だけであることは正当にあり得るためこの線を引く。

## 文脈解決

control.sock の解決順は `ORBE_STATE_DIR`（非空の明示指定・最優先。`$ORBE_STATE_DIR/control.sock` を使い `ORBE_SOCK` は見ない）→ `ORBE_SOCK`（タブ注入の絶対パス）→ 既定の Application Support 直下（自ビルドのチャネルが焼いた bundle id・[channel](../platform/channel.md)）。tab は現タブ既定に `ORBE_TAB`（タブ注入の自 tab id）を読む。`task add` と `task condition` は呼び出し元タブとして `ORBE_TAB` を要求の封筒（[api](api.md#呼び出し元タブ封筒の-caller)）で control へ伝える（追加者と既定の付き先、待ちの条件の作業ディレクトリと会話に使う）。ほかのサブコマンドは載せない。config/ws/harness はインスタンス/WS 単位なので `ORBE_TAB` を読まない。外部（`ORBE_TAB` 無し）で tab の対象を省略すると usage エラー（exit 2）。

## 終了コード・エラー

- 成功=0、usage エラー（未知 key・引数不足・非数値 id・対象欠如等でクライアントが弾く）=2、RPC/接続エラー=1、`session restore` で 1 つでも `unknown` があった=1（打ち間違いを黙らせない）、`agent prompt` がエージェントの入力待ち（`waiting`）で止まった=3、同じくセッション終了（`clear`）で止まった=4、`wait` / `agent prompt` / `agent spawn` / `agent resume` / `automation trial --wait` の時間切れ=124。
- 時間切れに専用コードを与えるのは、待っていたイベントが来ていないのに `orb wait … && 次の処理` が進むのを止めるため——この CLI は成功していないのに 0 を返さない。124 は `timeout(1)` の慣習で、Orbe の文書を読まなくても意味が通る。時間切れは `--json` なら結果を stdout に出すが、それ以外では stdout に何も書かない（`text=$(orb wait …)` が偽のイベントを掴まないため）。`agent prompt` の 3 / 4 も同じ理由で非 0——答えは返っていないので `&& 次の処理` を進めない。3 と 4 を分けるのは対処が違うため（3 は答えを送る、4 は起こし直す）。
- Orbe 未起動や Orbe 外（socket 不達）は、クラッシュせず構造化メッセージ＋非 0 終了（`--json` 時は `{"error":{code,message}}`）。
- control の error は code/message をそのまま出す（値域外・不正 enum・未知/消せない workspace・未知 tab 等は control 側が弾く）。未知 key・型不一致はクライアントが `config_list` を SSOT に事前に弾く。

## 配布・PATH

ビルド成果物を `build-app.sh` が `.app/Contents/Resources/bin/orb` へ同梱し、ad-hoc 署名に含める。タブが materialize 開始時にこの bin dir をタブの `PATH` の先頭へ前置する（`ORBE_SOCK`/`ORBE_TAB`/`ORBE_REPORT_BIN` 注入と同じ機構）。CLI は GUI 本体と別名なので、**GUI 本体のディレクトリが PATH のどこに載っていても、`orb` は同梱 CLI に解決する**。これにより Orbe が生成した任意タブ（リポジトリ外 cwd を含む）で `orb` が当該インスタンスの socket に届く。global install や symlink は行わない。

`.app` で起動した Orbe は、GUI 本体のディレクトリをタブの PATH に載せない。`orb` の打ち間違いの `orbe` が GUI 本体に解決され、2 つ目の Orbe の起動になるのを防ぐため。載る経路は 2 つあり、どちらも断つ。libghostty のシェル統合が足す分は Orbe の既定で止める（[config](../platform/config.md)）。別の Orbe のタブから起動した Orbe が継ぐ分は起動時に外す（[notify](../agent/notify.md#tab-identityenv-で運ぶ)）。利用者が `~/.config/ghostty` で `shell-integration-features` を `no-path` なしに指定した場合と、`swift run`（バンドル無し）で起動した場合は載るが、`orbe` と打っても、起動中の Orbe が前面に出るだけで済む（[state ディレクトリの専有](../platform/persistence.md#state-ディレクトリの専有)）。

実体は `Sources/orbe-cli/`。設定適用の共有経路は設定パレットと共用する（[settings](../palette/settings.md)）。
