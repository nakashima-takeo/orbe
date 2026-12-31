---
title: 制御 API（外部 → Orbe）
description: Unix socket 上の JSON-RPC でタブ/workspace/エージェント/ハーネス/カレンダー/ジョブを操作する out-of-band 制御チャネルと、イベント履歴（seq）・待機・MCP ブリッジ・ツール群・対象になるタブの境界
updated: 2026-12-31
---

# 制御 API（外部 → Orbe）

外部やエージェントが Orbe 全体を操作するための out-of-band 制御チャネル。「人とエージェントが同じターミナルを扱える」の、エージェント側の入口がここ。エージェントの hook の状態報告は、このチャネルではなく端末ホストが受け取る（[agent/notify](../agent/notify.md)）。

## トランスポート

Unix ドメインソケット `control.sock`（パーミッション 0600）は [state ディレクトリ](../platform/persistence.md)直下に置く。Orbe は指定した経路と実体パスで同じディレクトリに到達できる場合に限り、そこで待ち受ける。実体パスに `control.sock` を付けたパスが `sun_path` の上限（UTF-8 で終端を含めて 104 バイト）を超える場合は、同じディレクトリを指す短い別名を使う。`../L/state` のような指定では、`..` までを解決し、その後の別名を残したパスも使える。どのパスも上限を超える場合は制御 API を無効にする。短い別名で待ち受けるのは、ソケットに所有プロセス ID を記録できるときに限る。

Orbe は、権限の設定と所有プロセス ID の記録を同じディレクトリの別の名前で済ませてから、ソケットを `control.sock` の名前で公開する。準備の間に別のプロセスが公開したソケットがあれば、それを残して自分の公開をやめる。所有プロセス ID は自分が作成したソケットだけに記録し、既にある記録は書き換えない。前のソケットの撤去から公開までと、終了時の照合から削除までは、同じディレクトリの `control.lock` のロックで 1 プロセスずつ行う。ロックを使えないときは、ロックなしで同じ手順を行う。

Orbe はタブの復元前にソケットを公開し、[動いている端末とタブの照合](../platform/persistence.md#動いている端末との照合)が済み、つなぎ直した端末が追いつくと待受を開始する。それまでの接続は拒否され、`orb` と `orbe-mcp` は `Orbe not running` を返す。追いつかない端末があるときと、端末ホストを使えないときの始め方も、照合の規則が持つ。公開を先に行うのは、復元するタブに `ORBE_SOCK` を渡すため。待受を遅らせるのは、先に受け付けると、シェルが動いているタブが見つからないことや、エージェントの状態が古いことがあるため。接続を待たせずに拒否するのは、端末ホストが応答しない間に呼び出し側が止まり続けることと、呼び出し側が中断した要求を後から実行することを防ぐため。追いつかないまま始めた端末では、追いつくまで、`list_tabs` と `resume_agent` が見るエージェントの状態は古いことがある。

Orbe 自身が公開し、現在も所有するソケットのパスだけを `ORBE_SOCK` として子プロセスに渡す。公開の失敗、待受の失敗・停止、ソケットの差し替え、別名の参照先の変更があれば渡さない。`ORBE_SOCK` を渡さないタブには `ORBE_MCP_BIN` も渡さず、プラグインの MCP サーバーは[ツールを提供しない](../agent/plugin-package.md#mcp-サーバー)。

[親との照合](cli.md#文脈解決)の基準は、`orb`・`orbe-mcp` の起動時に `ORBE_SOCK` が指すソケットである。起動前にパスを別インスタンスへ付け替えた場合は、付け替え先を親とみなす。存在しないディレクトリに続く `..` があれば、照合のためにその手前のリンクまで遡らない。

両クライアントは要求のたびに、接続の前後でソケットの実体を照合する。送信前には、相手の待受パスが接続先と同じディレクトリにあることと、相手のプロセス ID が記録された所有プロセス ID と一致することを確認する。所有プロセス ID の記録が無いソケットには、実体パスで接続する場合に限り送信する。短い別名で接続する場合に記録が無いときと、記録を読み取れないときは、接続せずに要求を中止する。

後続の要求でも照合するために保持するのは、最初に確認した state ディレクトリの実体である。同じ state ディレクトリで Orbe を開き直した場合、要求は開き直した Orbe に届く。state ディレクトリが別の実体に替わった場合は、並行する待機ツールを含む後続の全要求を中止する。所有プロセス ID の記録を一度確認した後は、記録の無いソケットには送信しない。

接続先を確認できなければ、会話の `orbecontrol` を含め、ジョブの所属にかかわらず送信を中止する。接続直後に相手が切断した場合は切断エラーを返す。

プロトコルは改行区切りの JSON-RPC 2.0。[登録したデバイス](remote.md)からの TCP の接続にも、同じプロトコルと同じ処理で答える。待受ソケットはプロセスごとに 1 つとし、終了時に自分が作成したソケットを削除する。接続の受付・受信・行分割・応答・イベント配信・タイムアウトは専用キューで直列に処理し、libghostty の surface API と AppKit を使う操作はメインスレッドで実行する。

接続 fd は accept 後に非ブロッキング化し、I/O がキューをブロックしない——詰まった 1 接続が accept・他接続・event 配信・timeout を巻き添えにしないため。送信は per-connection 出力バッファ経由で、書込不可は書込可能まで待機・EINTR はリトライ・EPIPE 等は切断。出力滞留が 8 MiB を超えた接続と、改行が来ないまま受信の 1 行が 8 MiB を超えた接続は切断する（メモリ枯渇防止）。受信の上限を送信に揃えるのは、大きな応答で受け取った内容を、そのまま要求に入れて送り返せるようにするため。

応答ではない行が届くのは、`watch_state` を送った接続だけ。応答の後に、`id` の無い[変化の知らせ](state.md#変化の届き方)が届く。

### 要求に答えるもの

タブ・workspace・端末・エージェント・ハーネス・設定の要求と、[ジョブの会話](../platform/jobs.md#会話を開く)を開く要求には、[`SessionController`](../platform/workspace.md) が答える。ウィンドウが無くても、これらを操作できるようにするため。

ウィンドウが無いと失敗するのは、画面に出す動詞（`open_file`・`open_diff`・`completion_*`）だけ。ウィンドウが無い間は `-32000 "no window"` で失敗する。ただし、`completion_update` と `completion_end` は、応答せずに捨てる。[画面を閉じている](../terminal/core.md#画面を閉じる開く)間は、ウィンドウが隠れているだけなので成功する。`open_file` と `open_diff` で開いたものは、次に画面を開いたときに出る。

ほかの動詞は、ウィンドウが無くても成功する。ただし、ウィンドウが無い間の `config_set` は、見た目と端末には反映しない。値は保存し、次に起動した Orbe が、ウィンドウを作るときに反映する。

### 見えていない間の応答

Orbe が見えていない間も、応答の速さは使用中と変わらない。しばらく使っていなかった後の、最初の要求も同じ。画面をロックした Mac でも、`orb`・MCP・エージェント・ジョブが Orbe に待たされずに進めるようにするため。

macOS は、ウィンドウもメニューバーの項目も見えていないアプリ（画面のロック中や、ほかのアプリの全画面表示中を含む）の優先度を下げる（App Nap）。Orbe は、起動から終了まで App Nap を止める。動いているものがある間だけ止めると、使っていなかった後の最初の要求への応答が遅れる。

- **優先度を使用中と同じに保つ指定（`.latencyCritical`）を付ける。** Apple は録音や録画のような用途に限るよう勧めているが、付けないと、App Nap を止めても優先度は使用中より低く、Mac の負荷が高いと応答が遅れるため。
- **Mac のスリープは妨げない。** スリープしている間は、Orbe も止まり、応答しない。
- **見えない間の CPU と電力の消費は、画面の更新を止めて抑える。** 端末の描画（→ [terminal/core](../terminal/core.md#可視性の同期外部契約)）と、[時刻に沿って変わる表示](../chrome/chrome.md#見えない間の表示)は、見えない間は止まる。ただし、時刻に沿って変わる表示のうち、更新がまれか短いものは続ける。

## エラー

失敗は `error.code` で伝える。この語彙は `swift test` が実 `Connection` 上で 1 対 1 に固定する。

- `-32700` 行が JSON テキストとして読めない（壊れた JSON・不正 UTF-8・最上位スカラ・[上限](../agent/harness.md#acp-v1-接続契約)の 128 段を超える入れ子・`1e400` のように大きすぎる数）。`id` は null。
- `-32600` JSON だがリクエストオブジェクトでない（配列・`method` 欠落）。`id` は取れれば返す。`id` が、負の無限大として読まれる数（`-1e400` など）のときも `-32600` で、`id` は null。
- `-32601` 未知の method。method 名だけで決まり、ウィンドウの有無を見ない——「その動詞が無い」と「今は実行できない」をクライアントが状態に依らず区別できるように。
- `-32602` params の欠落・型不一致・値域外と、動詞が受けない引数の鍵（入れ子のオブジェクトの欄を含む）・オブジェクトでない params・封筒の知らない鍵・真偽値でない `fromJob`。
- `-32004` 宛先（tab / workspace / ジョブ / 優先順の候補など）が見つからない。宛先 ID を解決へ直に渡すメソッド（`get_tab_text` / `send_text` / `send_key` / `completion_accept`）は `tabId` の欠落もここに落ちる（型の違う `tabId` は、ほかの引数と同じく `-32602`）。
- `-32009` 書き換えの元にした版が、今の版と違うか、書き換えるものが無い。何も変えず、文言に今の版か、無いことを添える（対処は、読み直して、直して、送り直す。引数の誤りの `-32602` とも、今の状態ではできない `-32000` とも分ける）。
- `-32006` `wait_for_event` の `after` が履歴の保持範囲より古い（対処は seq を取り直す。呼び出し側のバグである `-32602` と分ける）。
- `-32000` 実行できない（ウィンドウが無い間の、[ウィンドウが要る動詞](#要求に答えるもの)の呼び出し・spawn 失敗・端末専用動詞のハーネスタブ宛呼び出し `tab is not a terminal`・アプリ終了確定後の `close_tab` / `remove_workspace` / `restore_sessions` / `harness_plugin_*`（`harness_plugin_list` を除く） / `harness_priority_set` / `harness_priority_note_set` / `harness_trust_revoke` `application is terminating`〔終了確定直後に `ControlServer` を即時停止して新規受付停止・既存接続切断・受け手の解除を行うため、受け手の側の防御契約〕・ハーネス設定 DB 利用不可〔`harness_status` を除く `harness_*` 動詞〕・ハーネスのプラグインの登録・更新・自動更新の切替・解除の失敗・消せない workspace の削除・Home の root 変更・`prompt_agent` の busy / つなぎ直しの途中 / 入力を受けない端末 / シェルの起動前・端末を起動できない間の `spawn` / `spawn_agent` / `resume_agent`・`get_tab_text` の文字が届かない・まだ起動していないタブへの `get_tab_text`・エージェントのいないタブと DB を使えないときの `read_conversation`・中身を受け取っていない待ちへの `get_request`・ready 待ち中のエージェント消滅・[ジョブの動詞](#ジョブの登録と確認の動詞)でのジョブ DB 利用不可と、今の状態ではできない操作）。

デバイスからの接続にだけ返す番号（`-32010`〜`-32013`）は、[remote](remote.md#エラー) が持つ。

無応答契約を持つのは `completion_update` / `completion_end` の 2 つだけで、他は必ず 1 行応答を返す——読めない行にも返すことで、クライアントが応答待ちでハングしない。無応答の 2 つは、拒否すべき要求（知らない鍵・型違い・オブジェクトでない params・知らない鍵を持つ封筒）を何もせずに捨てる。

### 引数の照らし

どの動詞も、受ける引数の鍵と型を動詞の表に持つ。使う表は接続の相手で決まり、`control.sock` の接続は、この文書の動詞をすべて使える（デバイスの接続は [remote](remote.md#使える動詞)）。受け口は method を表で引き（無い method は封筒と params の形によらず `-32601`）、封筒が `jsonrpc`・`id`・`method`・`params`・[`fromJob`](#ジョブからの要求) のほかに鍵を持たないこと（`unknown <鍵>`。書き損じた `params` を省略と読むと引数が黙って消える）、`params` がオブジェクトであること（省けば引数なし。配列・数・文字列・真偽値・`null` は `invalid params`）、表に無い鍵が無いこと（`unknown <鍵>`）を照らしてから動詞に渡す。動詞は引数を全部読んで型を確かめてから宛先を解き値を確かめるので、知らない鍵と型の違う値の拒否（`invalid <鍵>`）は、宛先が見つからない・値の不正より先に返る。型の違う値を省略と同じに読む動詞は無い——書き損じた鍵や型違いの値が黙って既定に倒れると、AI は指定が効いたと思ったまま別のことが起きる（ホームでタブが開くなど）。入れ子のオブジェクトは読む動詞が自分の欄で照らし、拒否のエラーは場所を示す（`unknown chain[0].effort`）。

ジョブの定義のような JSON の値は、数を書き換えずに読む。制御 API のほかの引数の読み方では、`9136.7` のような小数が、近い別の値になることがあるため。入れ子が深すぎる値と、読めない大きさの数を含む要求は、`-32602 invalid params: <理由>` で拒否する。

`cwd` と `rootPath` は絶対パスだけを受ける。相対パス・`~` 始まり・空・制御文字を含む文字列は、型の違う値と同じ段階で拒否する（`-32602 invalid <鍵>: must be an absolute path`）。要求には呼び出し元の cwd が載らず、相対パスを受けると指定と違う場所でタブが開くため。相対パスと `~` は送る側が絶対パスへ直す（`orb` の規則は [cli](cli.md#共通)）。

`cwd` と `rootPath` は、実在するフォルダを指さなければならない（シンボリックリンクは辿った先で見る）。型と字句を確かめた後、宛先の workspace を探す前に実在を確かめ、実在しないパスか、ファイルを指すパスなら `-32602 invalid <鍵>: not an existing directory: <パス>` で拒否して、何も変えない。[端末ホスト](../terminal/host.md)は、渡された作業フォルダに移れなくても失敗せず、別の場所でシェルを起動する。確かめずに渡すと、呼び出し側が気付けないまま、指定と違うフォルダでタブやエージェントが動く。`resume_agent` は、その会話が既に開いていて `cwd` を使わない場合も拒否する。渡した値の正しさが、会話が開いているかどうかで変わらないようにするため。確かめるのは渡された値の実在だけで、省略したときに使うフォルダは確かめない。開く権限の無いフォルダを渡した要求は成功し、端末は別の場所で起動する。

### ジョブからの要求

封筒の `fromJob`（真偽値。省略は false）は、ジョブのコマンドか、ジョブの会話からの要求であることを示す。真偽値以外は、どの動詞でも `-32602 invalid fromJob`。

タブを開く動詞——`spawn`・`spawn_agent`・`resume_agent`・`restore_sessions`・`create_workspace`——は、これを読んで、開いたタブを[ジョブのタブ](../chrome/chrome.md#ジョブのタブ)にする。`resume_agent` と `restore_sessions` が、既に開いているタブを返すときは、そのタブを変えない。ほかの動詞は読まない。

`orb` と `orbe-mcp` は、`ORBE_JOB_WORKSPACE` が有効な UUID で、起動時に非空の `ORBE_SOCK` が指したソケットと[要求の接続先](cli.md#文脈解決)が一致する場合に限り、要求に `fromJob: true` を付ける。別インスタンスで開いたタブにジョブの所属を引き継がないためである。`fromJob` は送り手の申告なので、動詞や MCP ツールの引数には含めない。

### 版の違う相手

[更新のための終了](../platform/update.md#更新のための終了)の後も、タブの中では、前の版の `orbe-mcp`・`orbe-request` と、zsh が読み込んだ前の版の補完の関数が動き続け、同じ `control.sock` で新しい Orbe につなぐ。`orb` は、実行するたびに `.app` の中のものが起動するので、版は違わない。登録したデバイスのアプリとの間で変えないものは、[remote](remote.md#版の違うアプリ) が持つ。公開した後は、次のものを守る。

- **これらが呼ぶ動詞には、足すことしかできない。** MCP のツールと同じ名前の動詞と、`await_request_answer` と、`completion_update`・`completion_end`・`completion_accept` がこれに当たる。動詞・引数・応答の項目は、名前・型・意味を変えず、消さない。知らない動詞と引数は拒否するので、消すと、前の版からの呼び出しが失敗する。足す引数は、省けるようにする。
- **封筒の鍵も同じ。** 前の版の `orbe-mcp` は、ジョブの中では [`fromJob`](#ジョブからの要求) を付ける。
- **応答は、空白の無い 1 行の JSON で返す。** 補完の関数は JSON を解析せず、`"id":<番号>`・`"buffer":`・`"cursor":` の並びを文字列で探すため。
- **失敗は、`error.message` の文字列で伝える。** `orbe-mcp` は、これをそのままエージェントに見せる。
- **ソケットの置き方と、所有プロセス ID の記録の形も変えない。** `orbe-mcp` と `orbe-request` は、要求のたびに[ソケットを照合する](#トランスポート)。`control.sock` は、同じ state ディレクトリの中で作成したソケットそのものとし、リンクにしない。待ち受けるプロセスの ID を、ソケットの拡張属性 `dev.orbe.control.pid` に、32 ビット整数（リトルエンディアン）で記録する。変えると、前の版の `orbe-mcp` のすべてのツールが失敗し、`orbe-request` は答えを受け取れない。
- **開発版の入れ替え（`scripts/swap-app.py`）が呼ぶ `quit_for_update` も変えない。** 新しい版の `scripts/swap-app.py` が、動いている前の版の Orbe に頼むため。

## 宛先 ID

配列インデックスでなく ID で指す。

- tab … タブの番号（正の整数）。再起動しても変わらず、使い回さない（[workspace](../platform/workspace.md#タブの番号)）。
- workspace … workspace の ID（UUID の文字列。保存と同じ大文字・ハイフン付きの 36 文字で返し、入力は大文字小文字を問わない）。再起動・改名・root の変更で変わらず、使い回さない——AI が書き留めた ID が、再起動の後に別の workspace を指すことが無い（[workspace](../platform/workspace.md)）。tab の ID と型が違うので、取り違えは形の誤りとして断られる。

workspace の ID を読む動詞は、どれも同じ規則で `workspaceId` を読む。欄が無ければ省略（動詞の既定）、UUID の文字列ならその workspace（今の workspace に無ければ `-32004 workspace not found`）、それ以外の値（整数・真偽値・UUID でない文字列・`null`）は `-32602 invalid workspaceId`。型違いを省略と同じに読まないのは、省略が動詞の既定の workspace を指すので、指定と違う workspace を黙って触るため。

例外は、既にあるジョブを指すとき。無くなった workspace の ID でも、ジョブが残っていれば受け付ける。受け付けないと、残ったジョブを調べることも消すこともできないため。

## イベントと履歴（seq）

制御 API が観測できる出来事は 4 種——`agent_state`（状態語の実変化）・`title`（画面に出る表示名の実変化。解決規則は [chrome](../chrome/chrome.md#タブタイトルの解決)）・`pwd`・`tab_closed`。イベント源はタブの表示名・cwd・agentState の実変化と、タブを閉じる処理の終わり。これらは、端末が知らせるタイトルと作業フォルダ（[terminal/core](../terminal/core.md#端末と画面の部品)）・エージェントの報告（[agent/notify](../agent/notify.md)）・会話名の解決（[agent/session-title](../agent/session-title.md)）・ハーネス会話のタイトル変更通知および状態投影（[agent/harness](../agent/harness.md)）・会話 DB に合わせたハーネスタブの cwd の更新（`pwd` は発火しない。[platform/persistence](../platform/persistence.md#復元の挙動)）・⌘R の改名・workspace の root の変更から生まれる。優先順位が上のタイトルに隠れている下位のタイトルの変化では、`title` は発火しない。**生の PTY 出力はイベントにならない**。`tab_closed` は、そのタブの最後のイベントになる。

全イベントに、kind やタブを問わず **1 本の単調増加 `seq`**（1 始まり・プロセス内のみ・永続しない）を振り、直近の一定件数を履歴として保持する。列を 1 本にするのは、待機のフィルタが kind とタブを自由に組み合わせるため——列が分かれると「この位置より後」を 1 つの数で言えない。

イベントの形は `{kind, tabId, seq, value?, message?, sessionId?, failed?}`。`value` は kind 固有（`agent_state` は状態語で、報告が消えたときは `clear`。`title` は画面と同一の表示名、`pwd` は path。`tab_closed` は持たない）。`message` / `sessionId` は `agent_state` だけが持ち、その遷移の時点でタブが持っていた文言と session id（無ければキー欠落）——配信時にタブを読み直す形にしないのは、done→idle の消費や次の遷移と競合するため。端末ホストが落ちて[開き直した](../terminal/core.md#端末ホストが終わったとき)タブは、`tab_closed` を出さず、状態の報告が無かったタブでも `clear` を 1 回出す——エージェントが消えたことを、待っている側に伝えるため。起動の応答を待つ間に端末ホストを使えなくなって起動前に戻ったタブ、端末の[起動に失敗した](../terminal/core.md#端末の状態)タブ、シェルが終わって[画面だけが残った](../terminal/core.md#タブと端末を閉じる)タブも、同じ理由で `clear` を 1 回出す。シェルが終わってそのまま閉じるタブは、`tab_closed` だけを出す。

`failed: true` は、ターンが失敗して（API エラー・利用上限）`done` になった `agent_state` にだけ付き、`message` は失敗の文言になる。失敗はこの欄で見分ける——文言は表示言語で変わるため。付くのは、[端末への状態の通知](../agent/notify.md#codexagy-の状態)が届く codex・agy のタブだけ。claude の hook の報告は API エラーと完了を区別せず、ハーネスタブのイベントもこの欄を持たない。

codex・agy の `sessionId` は、`done` か `waiting` のイベントから取る。`working`・`idle` のイベントのものは、まだ無いか、前の会話のものでありうる——状態の通知が、会話 ID を運ぶ hook の報告より先に届くため。hook の報告が届かないタブ（hook が未承認かデーモン経由の codex、ssh 先の codex・agy など）では、どのイベントからも取れない——無いか、同じタブで前に動いていた同じ CLI の会話のものになる。

**成功応答の最上位には常に `seq`** が載る——その操作の時点での履歴位置で、これより大きい seq のイベントはその操作より後に起きたもの。`send_text` や `spawn_agent` の応答の `seq` をそのまま次の待機の `after` に渡せる。イベントで完結する応答（`wait_for_event` の一致・`prompt_agent` の結果・spawn / resume の ready）の `seq` は**そのイベントの seq**であって応答時点の最新ではない——履歴から返した場合に、そのイベントと応答の間のイベントを次の `after` で取りこぼさないため。エラー応答には載らない。

この保証は、制御キューが FIFO であることに拠る。main での操作 A の応答は A より前に積まれた全イベントを見た後に書かれ、A が引き起こすイベント（PTY 書込み → hook の報告か端末への状態の通知 → 端末ホスト → main）は必ずその後に積まれる。操作の中で同期的に emit される経路（`focus_tab` が見せたタブの `done` を `idle` へ戻すときの `agent_state` など）は例外で、その応答の `seq` は自分が起こした遷移を含む。

### エージェントのターンの終わりを待つ手順

`spawn_agent` の `prompt` で渡した最初の入力の結果と、`prompt_agent` が `waiting` で返った後の最終応答は、`wait_for_event` で待つ。`working` / `waiting` の間は、`prompt_agent` を送り直せないため。

1. `tabId` を付け、`kinds` は `agent_state` と `tab_closed`、`value` では絞らず、`after` に起点の `seq` を渡す。起点は `spawn_agent` か `prompt_agent` の応答。`waiting` に `send_key` で答えたなら、答えを確定したキーの応答。
2. 次のどれかが出るまで、返った `seq` を次の `after` に渡して繰り返す。
   - `agent_state` の `done`（`message` が最終応答。`failed: true` があれば、失敗したターンで、`message` は失敗の文言）・`waiting`（次の質問か承認。答えたら 1 から繰り返す）・`clear`
   - `working` か `waiting` を受けた後の `agent_state` の `idle`。ターンは最終応答なしで終わっている（承認を Esc で拒否したときや、応答を中断したときなど）。`prompt_agent` の `waiting` も、受けたものに数える。どちらも受けていない間の `idle` は起動の報告で、`spawn_agent` の応答の後に届くことがある（codex・agy と、時間切れで返ったとき）ので、読み飛ばす。agy の[フォルダの信頼](../agent/launch.md#agy-のフォルダの信頼)の確認（`sessionId` の無い `waiting`）に答えた直後の `idle` も、最初の入力の前のものなので、読み飛ばす
   - `tab_closed`

`working` は読み飛ばす。時間切れ（`timedOut:true`）の応答も `seq` を持つので、それを `after` に渡して待ち直す。長い作業では `timeoutMs` を明示する。

agy の会話を再開したタブと、codex か agy が終了した後に同じタブで起動した agy では、最初の入力の前に `working` → `idle` が届くことがある（[agent/notify](../agent/notify.md#codexagy-の状態) の制約）。この `idle` は、最終応答なしで終わったターンのものと見分けられないので、上の手順で最初の入力の結果を待つと、応答なしで終わったと誤認する。次のどちらかで避ける。

- 最初の入力を `prompt_agent` で送り、結果をその応答で受け取る。`prompt_agent` は `idle` では返らない。起動処理の `working` と重なると `agent busy` で拒まれるが、何も送られていないので、時間をおいて送り直す。
- 新しい会話でよければ、`spawn_agent` の `prompt` で新しいタブに起こす。新しいタブでは、起動処理の `working` は状態に出ない。

## ツール

JSON-RPC メソッドと MCP のツール名は 1:1 で対応し、各ツールの `inputSchema` の欄はその動詞が受ける引数の鍵とちょうど同じ。ただし `config_*`・workspace CRUD・`focus_tab`/`close_tab`/`open_file`/`open_diff`・`read_conversation`・`get_request`・`await_request_answer`・`completion_*`・`harness_*`・`job_export`・`job_import`・`job_open_conversation`・`quit_for_update`・`watch_state` は socket 専用で、MCP のツールには出さない。`config_*`・workspace CRUD・`focus_tab`/`close_tab`・`harness_*`・`job_export`・`job_import`・`job_open_conversation` を呼ぶのは `orb`（→ [cli](cli.md)）、`completion_*` を呼ぶのは zsh の補完の widget（→ [completion](../palette/completion.md)）、`await_request_answer` を呼ぶのは claude の hook の `orbe-request`（→ [notify](../agent/notify.md#確認に答えるフック)）、`quit_for_update` を呼ぶのは開発版の入れ替え（`scripts/swap-app.py`）。`open_file`/`open_diff`・`read_conversation`・`get_request`・`watch_state` を呼ぶ同梱のクライアントは無く、呼び出し側が control.sock へ直に要求を書いて呼ぶ。`read_conversation`・`get_request`・`watch_state` は、[登録したデバイス](remote.md#使える動詞)のアプリも、TCP の接続で呼ぶ。

- `list_workspaces` → `{workspaces:[…]}` … id・name・rootPath・active・tabCount・activated・dormantAgentCount。`activated` は配下に[activatedタブ](../platform/workspace.md)が1枚以上あるかを表す現在値で、0タブまたは全タブ未activatedならfalse。`tabCount` と `activated` はタブ行に並ぶタブだけを見て、[Home](../chrome/home.md#固定のタブ) の固定のタブを含まない。`dormantAgentCount` は現在残る未消費の復元チケット（休眠端末エージェントと永続復元・閉じたエージェント復元の休眠ハーネスタブの合算。新規起動ハーネスタブは背景でも即時起床するため含まない）を持つタブの数で、[ジョブの実行が使っている会話](../agent/harness.md#ジョブの会話のタブ)のタブは、実行が終わるまで数えない。混在workspaceでは `activated: true` と正の値が同時に成立する。0タブworkspaceを前面化した場合は `active: true, activated: false, dormantAgentCount: 0` となる。
- `list_tabs {workspaceId?}` → `{tabs:[…], seq}` … tabId・workspaceId・workspaceName・kind（`"terminal"` | `"harness"`）・title（両形態とも画面と同一の表示名。解決規則は [chrome](../chrome/chrome.md#タブタイトルの解決)）・cwd（休眠ハーネスタブは選択再結合前の保存キャッシュ値。DB 正本 `cwd` を事前参照するのは `open_file` / `open_diff` のみで、再結合による収束時もハーネスタブは `pwd` イベントを発火しないため最新値は `list_tabs` で再取得する）・agentState（端末の状態語または接続中・接続済みハーネスタブの投影状態語 `"waiting"` / `"working"` / `"done"` / `"idle"`。接続試行中のハーネスタブは `"working"` を返し、失敗・取消で消去、初回入力なし接続完了で `"idle"` へ遷移する。未報告・未接続・休眠は `null`）・agentSessionId（端末 resume 用・未設定またはハーネスタブは `null`）・active（その workspace で選択中のタブ。背景 workspace でも 1 枚 true で、前面かは `list_workspaces` の `active` と合わせて分かる。[Home](../chrome/home.md#固定のタブ) の固定のタブは一覧に出ないので、それを選んでいる間の Home には true のタブが無い）。`workspaceId` 省略は全 workspace 横断、指定でその workspace のタブだけ（未知 id は `-32004`）。タブ順。`seq` は snapshot 時点の履歴位置で、tab の状態と同じ瞬間の値。
- `list_agents {workspaceId?}` → `{agents:[…]}` … 指定 workspace（省略はアクティブ WS、未知 id は `-32004`）で利用可能なエージェント CLI（PATH 検出 ∪ その workspace の実効カスタム起動コマンド）を列挙する（読み取り専用）。各要素は `{command, path, launchCommand?}` で、`path` は PATH 解決済みの絶対パス（PATH 未検出かつカスタム設定のみの要素は `null`）、`launchCommand` は実効カスタム起動コマンドが設定されているときだけ載る。アプリ保持の検出結果と実効設定をそのまま返し、新規検出（login shell 起動）は起こさない。検出未完了かつカスタム設定無しでもエラーにせず**空配列を返す**。`spawn_agent` / `resume_agent` に渡す command の候補源。
- `get_tab_text {tabId, scrollback?}` → `{text}` … 画面テキスト平文。scrollback 真で履歴全体、偽で最新の画面（人がスクロールして見ている位置によらない）。文字を端末ホストから読むタブで、文字が 10 秒以内に届かないか、待つ間に端末ホストを失うか、つなぎ直しを断られるか、タブを閉じれば `-32000 "terminal not responding (screen text not read; retry later)"`——空の画面と区別するため。この Orbe がまだ起動していない休眠中のタブは、同じ理由で `-32000 "tab is dormant (no screen)"`。
- `read_conversation {tabId}` → `{prompt?, response?}` … エージェントのタブの[直前の指示と最後の応答](../agent/last-exchange.md)の全文。端末とハーネスのどちらのタブでも、休眠中でも読め、タブを起こさず、選択と状態も変えない。socket 専用。
  - `prompt` は `{text, truncated}`、`response` は `{text, truncated, answersPrompt}`。`truncated` は、[上限](../agent/last-exchange.md#1-件の大きさ)を超えて末尾を切ったか。`answersPrompt` は、[直前の指示への答えか](../agent/last-exchange.md#応答が指示への答えか)。記録の無い項目は省き、どちらも無い会話も成功として返す。
  - 未知の `tabId` は `-32004`。エージェントのいないタブは `-32000 "tab has no agent"`、保存先の DB を使えなければ `-32000 "conversation unavailable: …"` で、どちらも「記録が無い」と区別する。
- `send_text {tabId, text}` … ペースト相当で PTY へ書く。bracketed paste 下では改行を含めても**自己実行せず**プロンプトに留まる。コマンド実行は別途 `send_key` の enter。`send_key`・`prompt_agent` と同じく、表示中のタブに送っても、人が選択している範囲とスクロールの位置を動かさない。タブを ghostty の読み取り専用（`toggle_readonly`）にしていても届く。読み取り専用は、画面からの入力だけを止める。
- `send_key {tabId, key}` … キー名（case-insensitive。修飾は `+` 連結）のキーを 1 回押して離す。端末モード（legacy / kitty keyboard protocol / application cursor 等）に応じた符号化は、[端末ホスト](../terminal/host.md#画面側との分担)が libghostty-vt で行う——ペースト経路は制御文字を strip するため、キーはキー経路でしか届かない。**端末のキー割り当てを通らない**——割り当ては人が画面で押したキーのためのもので、通すと、ユーザーの設定によってキーがプログラムに届かなくなるため。名前付きキー（enter/tab/escape/space/backspace/delete/上下左右/home/end/pageup/pagedown）には、修飾を付けられる（`ctrl+enter`・`shift+tab` 等）。単一文字（Unicode scalar 1 つ・制御文字以外）は、`ctrl+<char>` をレンジ制限なく符号化し（`ctrl+1` は端末の標準どおり素の `1`）、`shift+<char>` は大文字化して送る（大文字化しない文字は shift を修飾のまま渡す）。キー名は小文字化して解決するので `A` は `a`、大文字は `shift+a` で指定する。`alt`/`meta`/`option+<char>` は、`macos-option-as-alt` の値によらず Alt として符号化する（legacy 端末では ESC 前置）。`cmd`/`super` 付き単一文字・未知修飾・`+`・複数 scalar の grapheme・制御文字の単一指定は `-32602`——修飾を黙殺して素の文字を注入しないため（grapheme と制御文字は `send_text` で送る）。
  - 行の編集に使うキーは、単語の移動が `alt+b` / `alt+f`、行頭・行末が `ctrl+a` / `ctrl+e`、行の削除が `ctrl+u`。`alt+left` や `cmd+left` は、zsh・bash のプロンプトでは行の編集にならず、`;3D` のような文字が入る。
- `spawn {workspaceId?, cwd?, command?, select?}` … 新タブを開く。command 省略はシェル・指定はそれを直接起動。cwd 省略は [cwd を指定せずに起こすタブ](../chrome/layout.md#cwd-の確定)と同じフォールバック（対象 workspace の選択中タブの cwd → その workspace の rootPath）。`select` は既定 true で新タブを選び、false なら選ばずに起こす（人が見ている workspace・タブを変えない。前面の workspace が空表示のときだけは、見えないタブを作らないよう新タブを選んで見せる → [workspace](../platform/workspace.md)）。真偽値以外は `-32602`。戻り値は `{tabId}`。未知の workspaceId は `-32004` で、どの workspace にもタブを開かない。端末ホストにつながっていない間は、`-32000 "terminal host not available (no tab opened; restarting, or reopen it in Orbe)"` で、タブを開かない——動かないタブだけが残るのを防ぐため。
- `spawn_agent {command?, workspaceId?, cwd?, prompt?, timeoutMs?}` / `resume_agent {command, sessionId, workspaceId?, cwd?, timeoutMs?}` → `{tabId, workspaceId, agent:{command, path, launchCommand?}, ready, agentSessionId?, seq}` … 対象 workspace で利用可能な**外部 CLI エージェント**（`claude` / `codex` / `agy`。PATH 検出 ∪ その workspace の実効カスタム起動コマンド）を新しい端末タブで起こし、**既定で「準備できた」まで待ってから返す**（外部 CLI 限定で `harness` は起動対象外）。`spawn` との違いは、**外部 CLI の GUI 起動（⌘⇧A / ⌘⇧C）と同じ組成**——カスタム起動コマンド設定時はそれを `/bin/sh -c` で、未設定時は検出済みの絶対パスを直接使い、子プロセス PATH を注入する（[agent/launch](../agent/launch.md)）。応答の `agent` は `list_agents` と同形（PATH 未検出かつカスタム設定時は `path: null`、`launchCommand` あり）。`command` を渡さない `spawn_agent` は**対象 workspace の**実効 `default-agent` から外部 CLI を解く（アクティブ WS ではない。`default-agent` が `"harness"` の場合は利用可能な外部 CLI の先頭へフォールバックする）。`resume_agent` は[セッション ID の規則](../agent/launch.md#会話の再開の組み立て)（違反は制御キュー上で `-32602`）と対応 CLI（および明示された `workspaceId` の存在）を検証し、その会話（同じ CLI・同じセッション ID）が生きているタブで既に開いていれば全 workspace 横断で検出し、新しく起こさずそのタブを返す——同じ会話を 2 つの agent が同時に書くと記録が混ざるため。このときは待たずに返し、応答の `workspaceId` と `agent` はその既存タブが所属する workspace の実効設定から揃える（その workspace の現在の実効状態で対象 CLI を再解決できない場合——PATH 未検出かつカスタム起動コマンド未設定——も再利用を成功させ、`agent` は `{command, path: null}`〔`launchCommand` なし〕を返す）。`ready` はそのタブの agent が今 idle / done を報告しているか。codex・agy が終了か一時停止でシェルに戻ったタブも、会話 ID が残るので、既に開いているタブとして返す（`ready` は `false`）。CLI は動いていないので、続けて `prompt_agent` を送ると、文字はシェルに入る。開いていなければ、対象 workspace の利用可能エージェントを解決したうえで休眠のタブを足して起こす形で再開する（再開のコマンドを組むのは[休眠のタブの起床の 1 か所](../agent/launch.md#会話の再開の組み立て)）。明示的な `"harness"` 指定を含む利用不可 command は `-32602`、解決できる外部 CLI が無ければ `-32000`、未知 workspaceId は `-32004`。端末ホストにつながっていない間は、`spawn` と同じ `-32000` で、タブを開かない（既に開いているタブは返す）。
  - 「準備できた」は、起動より後にそのタブへ届く最初の `agent_state=idle`。待つのは、起動時の idle を hook で報告する agent（claude）だけで、どの agent を待つかは Orbe が持つ（[agent/plugin-package](../agent/plugin-package.md)）——呼ぶ側に agent 差を意識させない。待つ agent では idle を待って `ready:true` と `agentSessionId`（その報告が運んだ id）を返し、`seq` はその idle イベントの seq。待つ間に、端末の起動に失敗するか、端末ホストを使えなくなるか、エージェントが終われば、`-32000 "agent exited"`。codex / agy は待たず `ready:false` で即返す（`agentSessionId` 無し）。[端末への状態の通知](../agent/notify.md#codexagy-の状態)が届くタブでは起動直後に `idle` になるが、届かないタブでは起動時の報告が無く、待つと必ず時間切れになるため。`ready:false` は「続けて `prompt_agent` を送れる保証が無い」の意味。
  - `spawn_agent` の `prompt` は会話の最初の入力で、起動の引数のその CLI の席に置く（claude・codex・agy のどれでも使える。[agent/launch](../agent/launch.md#会話の最初の入力を添えた起動)）。空文字は渡さないのと同じ。応答を返す時点は渡さないときと同じ（claude は最初の idle、codex・agy は即時）だが、`prompt` を渡した起動の `ready` は agent によらず `false`——agent はすぐその入力に取り掛かるので、続けて `prompt_agent` を送れる保証が無い。
  - `prompt` で渡した最初の入力の結果は、応答の `seq` を起点に `wait_for_event` で待つ（[手順](#エージェントのターンの終わりを待つ手順)）。
  - `prompt` が要るのは codex への最初の入力。起こした直後の codex のタブへ文字と Enter を送ると、起動時の画面（更新の案内など）の既定の選択肢を Enter が確定することがある。`resume_agent` で起こした codex のタブも同じで、`resume_agent` には最初の入力を渡す口が無い。agy では、[フォルダの信頼](../agent/launch.md#agy-のフォルダの信頼)の確認が先に出ることがある。`prompt` で渡した入力は、信頼した後に送られる（agy 1.5.32 以上）。claude は起動時に idle を報告してから入力を受けるので、`prompt` を渡さずに起こして `prompt_agent` で問う形も使える（結果を 1 回で受け取れる）。
  - 時間切れ（`timeoutMs` 既定 30 秒・上限 24 時間・不正は起動前に `-32602`）は `{…, ready:false, timedOut:true, seq}`——spawn は成功しているので宛先を捨てない。`timedOut` の有無で、待たない agent と区別する。待機中にそのタブか、エージェントの状態が消えたら（`tab_closed` か、`agent_state` の clear）`-32000 "agent exited"`。
- `activate_workspace {workspaceId}` → `{activeWorkspaceId, tabIds}` … 背景/休眠 workspace を前面化し、選択中タブを即時に起こして表示し（ハーネスタブは会話 DB へ再結合）、隠れ端末タブを順次起こす（隠れハーネスタブは選択まで休眠を維持）。0 タブ WS は GUI どおり空状態を出す（シェルは自動起動しない・tabIds 空）。未知 id は `-32004`、workspaceId 欠落は `-32602`。既にアクティブな WS への activate は no-op で成功（冪等）。手元 Mac のアクティブ workspace も実際に切り替わる。
- `config_list {workspaceId?}` → `{settings:[{key, value, scope, type, domain}]}` … 全設定の実効値と由来（`workspace` / `global` / `default`）、型、値域を返す。対象 workspace の上書き、グローバル設定、既定値の順に解決する。`workspaceId` 省略時はアクティブな workspace が対象で、未知の ID は `-32004`。読み取り専用、socket 専用。
  - 範囲を持つ整数は `domain` に上下限・刻み・単位を返し、真偽値と列挙は `domain.values` に候補を返す。アプリ全体専用の `harness-fallback-threshold` は `type: "int"` で `domain` は `{"values":[100,95,90,85],"unit":"%"}`。同じくアプリ全体専用の `harness-fallback-overage` は `["never","after-plan"]`。両者の由来は `global` か `default` に限る。
  - `font-family` の候補は導入済み等幅フォント名。`tab-title-font-family` は非空の単一行文字列を受け付ける開いた列挙で、`domain` は `{"values":[]}`。`default-agent` の候補は対象 workspace で利用可能な外部 CLI と末尾の `"harness"`。
  - `harness-approval-policy` と `job-default-approval-policy` の候補は `["ask","auto","never"]`、`job-default-interaction-policy` は `["wait","fail"]`。
  - `agent-command-{claude,codex,agy}` と `harness-adapter-command-{claude,codex,agy}` は `type: "string"`。`domain.default` はそれぞれ既定の起動コマンドと、管理導入先がないときの `ShellPATH` フォールバックコマンド。明示したアダプタコマンドは管理導入先より優先する。`worktree-dir` は `domain.placeholders` に使用可能なプレースホルダーを返す。
  - `type: "map"` の `agent-state-icons` は `domain.keys` に状態名、`domain.symbols` に状態別の推奨シンボルを返す。`notification-sound-custom-done` と `notification-sound-custom-waiting` は `domain.keys` が `["file","name","duration"]`。
- `config_set {key, value, scope, workspaceId?}` → `{ok, key, value, scope}` … 設定パレットと同じ経路で設定を適用し、正規化後の値を保存して `value` に返す。`value: null` は指定した層の設定を解除する。未知のキー・型不一致・値域外・選択肢外・構文違反は `-32602`。socket 専用。
  - `scope` は `global` または `workspace`。`global` への `workspaceId` 指定と、アプリ全体専用の `harness-fallback-threshold` / `harness-fallback-overage` への `workspace` 指定は `-32602`。後者のエラーは `invalid scope: <key> is global-only and cannot be overridden per workspace`。`workspace` では `workspaceId` 省略時にアクティブな workspace を対象とし、未知の ID は `-32004`。グローバル設定とアクティブな workspace の上書きは即時反映し、非アクティブな workspace の上書きは次回の切替時に反映する。
  - 真偽値は JSON の `true` / `false` に限り、数値の `1` / `0` は拒否する。整数の設定も真偽値を拒否する。範囲外の整数と `harness-fallback-threshold` の選択肢外の値は丸めずに拒否する。
  - `default-agent` は PATH の検出状況にかかわらず `claude`・`codex`・`agy`・`harness` の 4 種類に限る。
  - `font-family` と `tab-title-font-family` は、空文字、空白だけの文字列、制御文字（U+0000〜U+001F、U+007F〜U+009F）を含む文字列を拒否する。`font-family` は導入済み等幅フォント名に限る。
  - `notification-sound-custom-done` と `notification-sound-custom-waiting` は文字列のマップで、`file` と `duration` が必須、`name` は任意。未知のフィールドは拒否する。`file` と `name` はフォント名と同じ非空・単一行の条件を満たす必要がある。`file` が `.` または `..` の場合や `/` を含む場合は拒否する。`name` は省略時に `file` を補う。`duration` は有限の秒数をミリ秒単位に丸めた結果が 0 秒超 10 秒以下のときだけ受理し、小数点以下 3 桁の文字列で返す。
  - `agent-state-icons` は任意の状態名とシンボル名の文字列マップを受け付ける。空のマップも有効な設定値となる。
  - `agent-command-{claude,codex,agy}` と `harness-adapter-command-{claude,codex,agy}` は前後の ASCII スペースを除去し、同期の字句検査と `/bin/sh -n` の両方で構文を検証する。
- `create_workspace {name, rootPath?}` → `{workspaceId, name, rootPath}` … `name` 空（trim 後）は `-32602`。`rootPath` は実在するフォルダの絶対パスで（[引数の照らし](#引数の照らし)）、省略はホームディレクトリ。端末ホストにつながっていない間も成功する。開くのはコマンドを持たないタブだけで、つながった後に起動するため。socket 専用。
- `rename_workspace {workspaceId, name}` … 未知 id は `-32004`、`name` 空は `-32602`。socket 専用。
- `set_workspace_root {workspaceId, rootPath}` … `rootPath` は実在するフォルダの絶対パス（[引数の照らし](#引数の照らし)）。`rootPath` を確かめた後は GUI パレットのディレクトリ変更と同一経路（対象 workspace の全タブの表示名の実変化を `title` イベントで送出・chrome 更新・永続化）。未知 id は `-32004`、[Home](../platform/workspace.md#home) は `-32000`。socket 専用。
- `remove_workspace {workspaceId}` … 未知 id は `-32004`。終了確定直後に `ControlServer` を即時停止（新規受付停止・既存接続切断・受け手の解除）し、受け手の側でも終了確定後は `-32000 "application is terminating"` で拒否する。Home と最後の通常 workspace は削除不可で `-32000`（理由はメッセージで分かる。可否は [workspace](../platform/workspace.md#home) の判断に従う）。配下にハーネスタブがある場合は確認を挟まず全件へ同期停止開始と閉鎖記録を行う。その workspace のジョブも、確認を挟まずに、動いている実行を中断して、履歴ごと消す（→ [jobs](../platform/jobs.md#workspace-とジョブを削除したとき)）。socket 専用。
- `focus_tab {tabId}` … そのタブを選択して、エディターを開いていれば閉じ、そのタブの面（端末は surface、ハーネスはホスト面。休眠ハーネスタブは会話 DB へ再結合）へフォーカスを移す（→ [chrome/layout](../chrome/layout.md) のフォーカス）。別 workspace のタブなら activate を伴う（手元 Mac のアクティブ workspace も切り替わる。途中の workspace は描かない）。前面にパレットなどのオーバーレイが開いている間は、選択とエディターの開閉だけが替わってオーバーレイは開いたまま残り、フォーカスはオーバーレイを閉じたときに移る——人がパレットに打っている文字や esc・↵ を、移り先の端末やエージェントへ届けないため（`open_file` / `open_diff` も同じ）。タブに結び付くオーバーレイ（「＋」のメニューと、ハーネスのカード直結ポップオーバー）だけは、結び付いたタブが見えなくなると閉じ、フォーカスは移り先へ着く。冪等。未知 tab は `-32004`。socket 専用。
- `open_file {tabId, path}` … そのタブの連のエディター（同じ worktree のタブが共有する → [editor/faces](../editor/faces.md)）でファイルを開いて Files の画面を選び（→ [editor/code](../editor/code.md)・[editor/shell](../editor/shell.md) の画面と本体）、タブを選び、エディターを開いて本体へフォーカスを移す（整形できる文書は、既に開いていなければ整形表示で開く → [editor/rendered](../editor/rendered.md#見せ方)。別 workspace のタブなら activate を伴う）。人がその文書を選ぶか、再起動で復元するまでは、文書に書かれた外部の画像を、押されない限り取得しない（→ [editor/rendered](../editor/rendered.md#開いた後に増えた画像)）。再起動の後、まだ表示していない連のタブを指定して呼ぶと、連の文書も復元される。`path` が保存されていた一覧に在れば、そのときの本文に書かれた画像を取得する。`path` は絶対か、`~` 展開の上でタブの実効 cwd からの相対——symlink は実体へ解く（別の綴りで開いても同じ文書、保存も実体へ届く）。休眠ハーネスタブ宛では、検証前に読み取り専用で会話 DB から正本 `cwd` を参照し（DB 利用不可・破損・未発見時はキャッシュ `cwd` へフォールバック）、検証通過後に再結合・正本連収束を行ってから正本連のエディターで開く（失敗時は休眠状態・連・画面・保存予約・再開接続を変更しない）。既に開いているファイルは今の文書にするだけ。開いた文書は普通の文書として開いている文書の列に入り（既に仮の文書として開いていれば普通の文書に変わる——人の次のクリックが入れ替えない）、連の根の下なら Files の画面の左の列のエクスプローラーがその祖先を開いて選択表示する（→ [editor/shell](../editor/shell.md)）。未知 tab は `-32004`、`path` 欠落・空は `-32602`、読めない・UTF-8 でないファイルと、Metal の装置が取れずテキスト面を作れない環境では `-32000`（それぞれ `cannot read: <path>`・`not UTF-8: <path>`・`no Metal device: <path>`。面は変わらない）。socket 専用。
- `open_diff {tabId, path, kind}` … そのタブの連のエディターで diff を Changes の変更タブの個別の diff として開き、Changes の画面を選ぶ（グラフタブを出していれば変更タブへ切り替わる。→ [editor/diff](../editor/diff.md)。エージェントが人に変更を見せる入口）。`kind` は `workingTree`（index の版 ↔ 作業ツリーの文書）か `staged`（HEAD の版 ↔ index の版）。`path` は `open_file` と同じ解き方（絶対か、`~` 展開の上でタブの実効 cwd からの相対）で、それを含む worktree の根と根からの相対パスにする（親ごと消えたファイルも、実在する祖先まで解いて根と比べる）——ファイル自体の symlink は解かない（diff は git の座標の上のもので、作業ツリーのパスがシンボリックリンクなら diff は「表示できない」の一文になる）。各パス成分の先頭にある `U+FEFF` は名前の一部として保持する。休眠ハーネスタブ宛では、`open_file` と同じく検証前に読み取り専用で会話 DB の正本 `cwd` とその worktree 根を参照し（DB 利用不可・破損・未発見時はキャッシュ `cwd` へフォールバック）、検証通過後に再結合・正本連収束を行ってから正本連のエディターで開く（失敗時は休眠状態・連・画面・保存予約・再開接続を変更しない）。`open_file` と同じく、タブを選び、エディターを開いて diff の本体へフォーカスを移し、左の列のソース管理の一覧でその行を選択表示する（行がまだ一覧に無ければ、行ができたときに。行が無ければ選択を外す）。同じ path と kind が既に開いていれば開き直さない（位置は保つ）。保持している一覧は、そのファイルの戻り先と一致すればキャッシュとして残し、違えば手放す（戻り先は固定しない → [editor/diff](../editor/diff.md#一覧の種類)）。見せた diff は、人が左の列で別の行を選べば入れ替わる。新しく開いた diff は、監視の知らせより先に呼ばれても（ファイルを書いた・`git add` した直後）、開いた時点の中身に追いついてから最初の変更へ送る。バイナリ・UTF-8 でない・読めない・競合中・git から取れないファイルと、サブモジュールとして見せられないディレクトリ（`workingTree` のとき）と、両側とも無いパス（`workingTree` なら index にも作業ツリーにも無い、`staged` なら HEAD にも index にも無い——タブの cwd からの解き方のずれや typo）でも diff は開く（本体に理由の一文。応答は `{ok:true}` のまま）。未知 tab は `-32004`、`tabId`・`path` の欠落・空と `kind` の欠落・未知の値に加えて、NUL を含む `path`（`invalid path: must not contain NUL`。タブ解決より前に拒否する）およびタブの worktree に属することを確認した後の相対パスに `.git` 成分（大文字小文字を区別しない）を含む場合（`invalid path: <相対パス>`）は `-32602`、git 管理外のパス（`not in a git worktree: <path>`）と、タブの worktree の外のパス（それを含む worktree の根がタブの連の根と違う。`not in the tab's worktree: <path>`）と、Metal の装置が取れない環境（`no Metal device: <path>`）は `-32000`（どれも画面は変わらない）。socket 専用。
- `close_tab {tabId}` … GUI（Cmd+W）と同一のカスケード——アクティブ workspace の最後のタブを閉じても、0 タブの空状態でアクティブに残る（ウィンドウは閉じない）。連の最後のタブを閉じるときは、その連のエディターの未保存の文書を確認せず黙って捨てる（無人の操作に確認は出せない → [editor/shell](../editor/shell.md)。連にほかのタブが残るなら、エディターは残る）。ハーネスタブでは [Stash](../agent/harness-stream.md#stash) の編集を確定する。ジョブが保持する会話はタブだけを閉じ、ジョブの実行を継続する。ほかの会話は同期して閉鎖を記録した後、停止処理を開始する。発言済みの会話とジョブが保持する会話には Stash と入力欄の書きかけを残し、未発言の通常のタブでは両方を削除する。`remove_workspace` でも[同じ保存規則](../platform/persistence.md#送信前の文)を適用する。応答の `seq` より前にタブが消える（応答直後の `list_tabs` に出ない）。未知 tab は `-32004`。終了確定直後に `ControlServer` を即時停止（新規受付停止・既存接続切断・受け手の解除）し、受け手の側でも終了確定後は `-32000 "application is terminating"` で拒否する。socket 専用。
- `session_log {since?, until?, limit?, sessionId?}` → `{events:[…], truncated}` … [寿命ログ](../platform/session-log.md)の生イベント列を、記録した順で返す（`ts` の順とは限らない → [ファイル](../platform/session-log.md#ファイル)）。各要素は `ts`（UTC・ミリ秒・`Z`）・`event`（`opened` / `closed`）・`workspace{name, rootPath}`・`cwd`・`agent{command, sessionId}`、`closed` はさらに `origin`（`agent` / `gesture` / `process` / `controlAPI` / `unresolved`）と任意の `reason`・`title`。`since` / `until` は閉区間の ISO 8601、`limit` は既定 1000・上限 10000 で、超えたら、先に記録した行から落として `truncated: true`。派生（閉じたまま戻っていないもの・時刻 T に生きていた集合）はこの API では作らず呼び出し側が組む——「戻っていない」は、`sessionId` ごとに最後に記録したイベントが `closed` で `list_tabs` の `agentSessionId` に無いもの。ファイル不在は空の成功。型違い・ISO として読めない値・値域外・JSON の真偽値を数として渡した `limit` は `-32602`。
- `restore_sessions {sessionIds}` → `{results:[{sessionId, status, workspaceId?, tabId?}]}` … 閉じたセッションを休眠チケットとして戻す（[寿命ログ](../platform/session-log.md)）。id ごとに、ログに最後に記録したイベントを引き、無ければ `unknown`、既に同じ id のタブ（live／休眠）があれば `already-present`、それ以外は所属 workspace（rootPath 照合。無ければログの名前・rootPath で作る）にチケットを足して `restored`（位置は[新しいタブと同じ](../chrome/chrome.md#タブの並びと新しいタブの位置)）。起動も選択も前面化もしない——起床は [layout](../chrome/layout.md) の規律に従う（アクティブ workspace に足した分は次の選択操作で、起動していないほかのタブと順次起き、背景 workspace の分はその workspace のアクティブ化で起きる）。ただしアクティブ workspace が空表示だったときだけは、見えないタブを作らないよう、足したタブを選んで見せる（そのタブはそこで起きる）。部分成功は成功、冪等。`sessionIds` は非空・上限 100・各 id は `resume_agent` と同じ[セッション ID の規則](../agent/launch.md#会話の再開の組み立て)に従い、違反は `-32602`。多数を一度に戻す入口はこれ（GUI の ⇧⌘T は 1 件ずつ）。終了確定後は `-32000 "application is terminating"` で拒否する。
- `get_request {requestId}` → `{requestId, kind, choices, …}` … エージェントが答えを待っている[問い合わせ](requests.md#中身を読む)の中身。`requestId` は、`watch_state` の `requests` で分かる。待っていない ID は `-32004`。答える動詞は、`control.sock` には無い（→ [答える](requests.md#答える)）。socket 専用。
- `await_request_answer {requestId, input, currentText?}` → `{output}` / `{}` … claude の[確認に答えるフック](../agent/notify.md#確認に答えるフック)が、登録したデバイスの答えを待つ。`input` は claude が hook に渡した JSON の全体、`currentText` は書き換えるファイルの今の中身。応答は、答えが決まるまで返さない。`output` は、hook が標準出力に書く文字列。次のときは `{}` を返す。socket 専用。
  - 接続の受け付けがオフか、登録したデバイスが無い。`input` を確認として読めない。
  - 確認が、デバイスの答えを待たずに[終わった](../agent/notify.md#出ている確認)。
  - 確認の始まりが、5 秒待っても端末ホストから届かない。
  - 同じ `requestId` の、新しい接続が来た。答えは、新しい接続に渡す。
- `quit_for_update {}` → `{accepted}` … [更新のための終了](../platform/update.md#更新のための終了)を頼む。確認があれば、人が答えてから応答する。`accepted` は、終了へ進むとき `true`、取り消されたとき `false`。ほかの終了の確認か処理が進んでいるとき、先に受けた `quit_for_update` に応答していないとき、アプリ全体の操作を止める確認の画面が出ているときは、確認を出さず、待たせずに `false` を返す。応答が無いまま接続が切れたら、ほかの終了が先に確定している。
- `prompt_agent {tabId, text, timeoutMs?}` → `{state, message?, failed?, seq}` / `{timedOut:true, seq}` … エージェントに問うて答えを待つ高水準動詞。テキストを送って enter を押し、**その送信より後**で最初にターンが止まる `agent_state`（`done` / `waiting` / `clear`）で返す。`clear` は、セッションが終わったか、codex・agy が終了か一時停止でシェルに戻ったことを表す。`message` はその遷移の文言（done なら最終応答。waiting なら質問文か、何の承認かを示す文言。無ければキー欠落）、`failed` は失敗したターンの印（[イベント](#イベントと履歴seq)と同じ）、`seq` はそのイベントの seq。利用側は seq を扱わない——送信が引き起こす遷移は制御キューの FIFO により待機より後に積まれるので、送信直後に済んだ遷移も取りこぼさない。
  - `waiting` で返った後の最終応答は、`wait_for_event` で待つ（[手順](#エージェントのターンの終わりを待つ手順)）。承認画面が出るたびに `waiting` で返るため、最終応答までに何度か繰り返すことがある。
  - **入力欄が空いている状態にだけ届く動詞**。対象が `working` / `waiting` なら `-32000 "agent busy"` で何も送らない——`waiting`（permission ダイアログ・質問〔claude の AskUserQuestion・agy の ask_question〕）へ text＋enter を打つと既定選択の確定＝ツール実行の承認を副作用として起こすため。waiting への応答は `send_key` が担う。このガードが効くのは報告される待ち（[agent/plugin-package](../agent/plugin-package.md)）だけで、報告経路の無いタブでは承認確定を防げない。agy のコマンド実行などの確認・計画の承認・フォルダの信頼の待ちは、[端末への状態の通知](../agent/notify.md#codexagy-の状態)が届くタブでだけ報告される。届かないタブで agy が報告する待ちは、質問だけ。報告の無いタブへは送れる。起こした直後の codex のタブ（`spawn_agent`・`resume_agent` のどちらで起こしたものも）へ送ると、起動時の画面（更新の案内など）の既定の選択肢を Enter が確定することがある——`spawn_agent` で起こす codex への最初の入力は `prompt` で渡す。
  - [追いついていない](../terminal/core.md#動いている端末へのつなぎ直し)端末は `-32000 "tab reconnecting (agent state not up to date; retry in a moment)"` で何も送らない——エージェントの状態が古く、`waiting` を見落とすことがあるため。少し待って呼び直せば通る。`send_text` / `send_key` は状態を見ないので、断らない。
  - 入力を受けない端末（起動していないタブ・[入力を受けない状態](../terminal/core.md#端末の状態)・シェルが終わった後）は `-32000 "tab not mounted"`——send が no-op なので黙って時間切れまで待つ形を作らない。起動を頼んで、その応答が届いていない端末は `-32000 "tab starting (shell not running yet; retry in a moment)"`——起動に失敗すると、待たせた入力は届かないため。未知 tab は `-32004`。待機中にそのタブが消えたら `-32004 "tab closed"`（タブ消滅はエージェントの状態ではないので `state` に混ぜない）。`timeoutMs` 既定 1 時間・上限 24 時間・不正は送る前に `-32602`。
- `wait_for_event {tabId?, kinds?, value?, after?, timeoutMs?}` → `{event, seq}` / `{timedOut:true, seq}` … 状態変化を待つ低水準の口。`kinds` ⊆ {agent_state, title, pwd, tab_closed}、`value` は kind 固有値の完全一致、`after` は「この seq より後」（0 可）。`after` を渡すと保持中の履歴を seq 昇順に見て、フィルタ一致が既にあれば**待たずにそのイベント**（最初の一致）で返し、無ければ待つ——`list_tabs` や書き込み応答の `seq` を `after` に渡せば、snapshot と待機の隙間に済んだ変化を取りこぼさず、前ターンの古いイベントも掴まない。`after` を省くと登録後のイベントだけで起きる。1 接続に複数の待機を張れ、応答は各リクエストの `id` で返る。**params は待機を張る前に検証する**——未知 kind・空 kinds・型違いの tabId / after / value・値域外の timeoutMs は `-32602`、`after` が保持範囲より古ければ `-32006`、最新 seq より大きければ `-32602`（観測しえない値＝呼び出し側のバグ）。黙って通すと「永久に一致せずただ時間切れ」「絞り込みが外れて別タブのイベントを掴む」という、呼び出し側から何も起きなかったのと区別できない形になるため。timeoutMs に上限を置くのも同じ理由で、際限なく大きな値は待機の期限が事実上訪れなくなる。
- `watch_state` → `{workspaces:[…], tabs:[…], requests:[…], seq}` … すべてのタブと workspace と、答えを待っている問い合わせの今の状態を返し、その後は、変わるたびに、変わった分を `state_changed` として同じ接続へ送り続ける（→ [状態の全体と変化](state.md)）。socket 専用。
- `completion_update` / `completion_end` / `completion_accept` … コマンド補完用（[completion](../palette/completion.md)）。前 2 つは**無応答**で、宛先不在でも、拒否すべき要求でも応答を出さない（打鍵ごとの update が accept fd に行を積まない）。`completion_accept` は、ウィンドウが無ければ `-32000 "no window"`、タブを解決できなければ `-32004`。読めない行にはエラー行を返すため、accept fd から読める行が accept 応答だけとは限らない——クライアントは `id` で自分の応答を選ぶ（[completion](../palette/completion.md)）。socket 専用。

### ハーネスの拡張と設定の動詞

`harness_*` の 13 動詞は、ハーネスの拡張（プラグイン・単発のスキル・エージェント・MCP サーバー・フック）の読込結果と、設定 DB が持つプラグインの登録と有効・無効、フォールバックの優先順、リポジトリの信頼を読み書きする。人が端末から点検・修正するための口で、agent に自分の拡張や信頼を変えさせないため MCP には出さない。信頼を記録する動詞は持たない——記録を作れるのは、[信頼の確認カード](../agent/harness-stream.md#信頼の確認カード)と設定パレットでの人の操作だけ。一方、workspace の場所は[信頼の根拠](../platform/workspace.md#信頼の根拠)になるので、`create_workspace`・`set_workspace_root` と、workspace を作り直すときの `restore_sessions` は、その場所を信頼済みにする。

- `harness_status {workspaceId?, dir?}` → `{workspace, targetPath, userRoot, config, repository, incomplete, plugins, unmatchedPluginOverrides, standalone, layerDiagnostics}` … 拡張カタログの全体。プラグインは無効・未信頼のものも含め、要素ごとに有効性・実効（`active`）・上書きの関係・診断を持つ。有効性（`validity`）は `valid` / `invalid` で、MCP サーバーはこれに、定義に誤りは無いが Orbe が起動しない `skipped` を加える。実行に使う MCP サーバーは、`connectedName` に[接続に使う名前](../agent/harness.md#同じ名前の-mcp-サーバー)を持つ。診断の `severity` は `error`（定義の誤り）・`warning`（使えるはずのものが使えない）・`note`（扱わない要素の読み飛ばしなど、確認を求めない事実）。`config` は `{available, unavailableReason?}`。
- `harness_plugin_list {workspaceId?, dir?}` → `{workspace, targetPath, repository, incomplete, plugins, unmatchedOverrides}` … プラグインの一覧と、カタログに無いプラグインへの DB の設定。

  `harness_status` と `harness_plugin_list` のプラグインは、[登録したもの](../agent/harness.md#プラグインの登録取得更新)なら `registration` を持つ。ローカルフォルダは `{kind:"local", path, registeredAt}`、GitHub は `{kind:"github", repository, url, ref?, subpath?, marketplacePlugin?, commit, autoUpdate, registeredAt, updatedAt, lastCheck?}`。`repository` は `owner/repo` で、ホストが github.com でなければ `<ホスト>/owner/repo`。`ref` は追従する完全な ref 名か固定したコミットで、省略はデフォルトブランチ。`lastCheck` は、アプリの起動後に最後に終わった自動更新の確認か手動の更新の結果 `{at, error?}`。取り消した更新は含めない。
- `harness_agent_list {workspaceId?, dir?}` → `{workspace, targetPath, repository, incomplete, agents}` … エージェントの一覧。名前、所属層（リポジトリ優先）、正準絶対パス `filePath`、パッケージ内相対パス `relativePath` の順に並べる。文字列は生 UTF-8 昇順とする。

  `harness_status` の単発・プラグインと `harness_plugin_list` のプラグインも、ファイルごとに `agents` へ収録する。各要素は `name`・`source`・両パス・`hasInstructions`・`validity`・`active`・`overrideStatus`・`diagnostics` と、省略可能な `plugin`・`description` を持つ。スキルも `SKILL.md` ごとに `skills` へ収録し、パッケージ内相対パス `relativePath` を添える。名前が衝突した全ファイルに `agentNameCollision`（スキルは `skillNameCollision`）を付け、個別の定義エラーとセクションの読込不完全（`incomplete.agents`）を区別する。
- `harness_priority_list` → `{chain}` … アプリ全体で 1 つの[フォールバック優先順](../agent/harness.md#フォールバック優先順と温存)。`chain` は `{cli, model, note?}` の配列で、未設定は `[]`。`note` は[用途メモ](../agent/harness.md#フォールバック優先順と温存)で、無ければ省く。引数は無い。
- `harness_plugin_set {plugin, enabled, scope, workspaceId?}` → `{ok, plugin, scope, workspaceId?, enabled, globalEnabled, workspaceOverride?}` … `enabled` は真偽か `null`。`null` は workspace では上書きの解除、global では既定（有効）へ戻す。
- `harness_plugin_register {path | repository, plugins?, autoUpdate?}` → `{ok, registered:[{plugin, registration}], failed:[{plugin, reason}]}` か `{ok:false, selectionRequired:{plugins:[{name, description?, selectable, reason?}]}}` … プラグインの登録。`path` はローカルフォルダの絶対パス、`repository` は `owner/repo` か https・SSH の URL で、どちらか 1 つを渡す。マーケットプレイスでは、登録する項目の名前を `plugins` に渡す。省いて、選ぶ必要があれば、何も登録せずに `selectionRequired` で項目を返す。登録できる項目が 1 つも無いときは、選択を求めず、項目ごとの理由を `failed` で返す。`ok` は、失敗した項目が 1 つも無いときだけ `true`。`plugins` と `autoUpdate: true` は `path` と一緒に渡せない。
- `harness_plugin_update {plugin}` → `{ok, plugin, updated, commit, previousCommit}` … GitHub のプラグインの更新。最新なら `updated` は `false`。登録が無ければ `-32004`、ローカルフォルダの登録なら `-32602`。
- `harness_plugin_auto_update_set {plugin, enabled}` → `{ok, plugin, autoUpdate}` … 自動更新の切替。エラーは更新と同じ。
- `harness_plugin_unregister {plugin}` → `{ok, plugin}` … 登録の解除。登録が無ければ `-32004`。
- `harness_priority_set {chain}` → `{ok, chain}` … 優先順を置き換え、保存後の並びを返す。`chain` は `{cli, model, note?}` の配列（`cli` は `claude` / `codex` / `agy`、64 件まで、`cli` と `model` の組の重複不可）か `null`（設定の解除。空の配列も同じ）。並び全体を置き換えるので、`note` を省いた候補はメモなしになる（`null` も同じ）。
- `harness_priority_note_set {cli, model, note}` → `{ok, chain}` … 優先順にある候補 1 つの用途メモだけを書き換え、保存後の並びを返す。`note` は文字列か `null`（メモの解除。空白だけの文字列も同じ）。候補が優先順に無ければ `-32004`。
- `harness_trust_list` → `{repositories:[{kind, path, trustedAt}]}` … 信頼の記録。workspace の場所を根拠にした信頼は、記録ではないので含めない。
- `harness_trust_revoke {path, kind?}` → `{ok, revoked, scope?, stillTrustedScope?}` … 信頼の取消。`kind` は `git` / `directory`。

`harness_status`・`harness_plugin_list`・`harness_agent_list` は 2 軸を独立に取る。`workspaceId`（省略はアクティブ WS）は読む設定の workspace、`dir`（省略はその workspace の rootPath）はリポジトリを探すディレクトリ。`dir` は実在するディレクトリの絶対パスでなければならない。省略時の rootPath が実在しなければ、親へ遡ってリポジトリを探さず、リポジトリ未解決（`repository.resolved:false`）としてユーザー層と DB の設定を返す。

`repository` は、信頼していれば `trustedBy` で[根拠](../agent/harness.md#信頼の根拠と起動の条件)を示す。`workspace` は workspace の場所であること、`record` は信頼の記録があること。両方あれば `workspace`。`trustedAt` は `record` のときだけ返し、未信頼ではどちらも省く。

登録と更新は、取得と検証が終わってから応答する。待つ間も、ほかの要求は処理する。終わる前に呼び出し側が接続を切ると、登録は取り消し、更新は続ける。登録すると、新しいフックと MCP サーバーが動くようになるので、止めたはずの登録が後から現れないようにする。更新は登録済みのプラグインを新しくするだけで、手動の更新どうしが 1 つの結果を共有するので、1 つの接続が切れても止めない。

`harness_plugin_set` の `scope` は `global` / `workspace`。`workspace` は `workspaceId` 省略でアクティブ WS、`global` に `workspaceId` を添えると `-32602`。

`note` は前後の空白を除いて保存する。改行・制御文字・不可視の書式文字を含むか、200 スカラー（Unicode スカラー）を超えれば `-32602`（理由と場所を示す。`invalid chain[0].note: must be a single line without newlines`）。

`incomplete` は読込の欠け（ユーザー層・リポジトリ層それぞれの、実行用と点検用）を示す。カタログに無いプラグインへの DB の設定の `catalogStatus` は、ユーザー層と調べたディレクトリ（`dir`、省略時はその workspace の rootPath）のリポジトリ層の範囲で、該当する一覧や定義の読込に欠けや破損が無く、リポジトリも解決したうえで見当たらなければ `orphaned`、そうでなければ不在を確かめられない `unknown` とする。DB の設定は名前で全リポジトリに効くため、他リポジトリや別 worktree で使われている可能性は `orphaned` の判定範囲外。

信頼の取消は次の順に解決する。① `path` が登録済みのスコープのパスとバイト列で一致すればそれを取り消す（`trust list` の出力をそのまま渡せる）。② 実在するディレクトリなら、ハーネスの起動と同じ規則でリポジトリを解決し、そのスコープが登録済みなら取り消す。③ 実在しないパスは、`kind` が `git` か省略のとき `<path>/.git` の git スコープを 1 段だけ照合する（削除済みのリポジトリの取消）。登録済みのスコープに直接一致した場合・通常ファイル等の非ディレクトリ・実在しないパスは親ディレクトリへ遡らない（② の実在ディレクトリのみ、リポジトリ内のサブディレクトリから worktree ルートを解決する）。複数のスコープに一致すれば `-32602`（`kind` の指定を求める）。登録が無ければ `revoked:false` で成功する。`path` が実在するディレクトリで、② の規則で解決したスコープがなお信頼済みであれば、取り消す記録が無かったときも含めて、そのスコープを `stillTrustedScope`（`{kind, path, trustedBy, trustedAt?}`）で返す。① の直接一致で同じリポジトリの別種の記録を取り消した場合と、workspace の場所を根拠に信頼が続く場合が、これに当たる。それ以外では省く。

検証の順は、プロトコル層で型・必須・語彙・識別子・パスの字句（`-32602`）→ `dir` の実在（`-32602`。`harness_plugin_register` の `path` も同じ）→ workspace（`-32004`）→ アプリの終了中（書き込みと取消のみ、`-32000`）→ 設定 DB（`-32000`）→ 優先順の候補（`harness_priority_note_set` のみ、`-32004`）。設定 DB が使えないとき、`harness_status` だけは `config.available:false` と理由を添えて成功し、ほかの 12 動詞は `-32000` で拒否する。

応答に環境変数とヘッダーの値を載せない。MCP サーバーは stdio なら環境変数の名前（`envKeys`）、http ならヘッダーの名前（`headerNames`）だけを出し、値は出さない。スキルの本文とエージェントの指示の本文も出さない。MCP サーバーの `url` と、MCP サーバー・フックの `args`（[ルート変数](../agent/harness.md#拡張カタログと信頼制御)だけ展開した値）は定義の値をそのまま出す。

### ジョブの登録と確認の動詞

ジョブ（[jobs](../platform/jobs.md)）の動詞は、ジョブ基盤が応える。Orbe の起動直後で、前の Orbe が残したプロセスを止めている間などに呼ぶと、操作できるようになるのを待ってから応える。`job_guide` だけは、ジョブ基盤によらず、すぐに応える。

- `calendar_list {calendarId?}` → `{calendars:[{calendarId, version, definition, error?}]}` … 登録したカレンダー。`calendarId` を渡すとその 1 件で、無ければ `-32004`。保存した定義を読めないものも省かず、`error` に理由を、`definition` に保存した JSON を載せる。
- `calendar_set {definition, version?}` → `{calendarId, version}` … カレンダーの登録と書き換え。
- `calendar_delete {calendarId}` → `{ok}` … 使っているジョブがあれば、ジョブと場所を示して `-32000`。
- `job_resource_list` → `{resources:[{name, capacity, version}]}` … 登録したリソース。
- `job_resource_set {name, capacity, version?}` → `{name, version}` … リソースの容量（1 以上）の登録と書き換え。
- `job_resource_delete {name}` → `{ok}`
- `job_guide` → `{sections:[{title, lines}], examples:[{title, tool, definition}]}` … ジョブとカレンダーの[定義の書き方](../platform/jobs.md#定義の書き方の説明)。`lines` は 1 行ずつの説明。`definition` は、`tool` が示すツールの引数 `definition` に、そのまま渡せる。
- `job_list {workspaceId?}` → `{jobs:[{workspaceId, workspaceExists, jobId, name?, version, enabled, error?, stoppedTriggerIds}]}` … 登録したジョブ。`workspaceId` の省略は、すべての workspace。workspace が無くなって残ったジョブは、`workspaceExists` が偽になる。保存した定義を読めないジョブも省かず、`error` に理由を載せる。`stoppedTriggerIds` は、[起動を繰り返しすぎて止めたきっかけ](../platform/jobs.md#起動を繰り返したときの停止)の ID の配列。
- `job_get {workspaceId, jobId}` → `{workspaceId, workspaceExists, jobId, name?, version, enabled, error?, definition, triggers:[{triggerId, kind, state, reason?, stoppedAt?, startsAt?, lastCheck?}]}` … 1 つのジョブ。保存した定義を読めないときも、保存した JSON を載せ、`triggers` は空にする。`triggers` は、`schedule` のほかのきっかけ。`state` は `active` か `stopped` で、止めた理由と時刻が `reason` と `stoppedAt`。`startsAt` は、[待っているできごと](../platform/jobs.md#起動を絞る順番)で起動する時刻。`lastCheck` は[監視コマンド](../platform/jobs.md#監視コマンド)の前回の結果で、`{at, succeeded, exitCode?, reason?}`。どの日時も UTC で書く。
- `job_set {workspaceId, definition, version?}` → `{workspaceId, jobId, version, enabled, stoppedTriggerIds, warnings}` … ジョブの登録と書き換え。`enabled` は、登録した後に[有効かどうか](../platform/jobs.md#登録と版)。`stoppedTriggerIds` は、登録した後も[止めたままのきっかけ](../platform/jobs.md#起動を繰り返したときの停止)の ID の配列。
- `job_dry_run {workspaceId, definition, days?}` → `{jobId?, currentVersion?, enabled?, issues, warnings, steps:[{stepId, timeoutSeconds?}], plans:[{triggerId, scheduledAt}], truncated, stoppedTriggerIds}` … [ドライラン](../platform/jobs.md#ドライラン)。`days` は 1〜366 で、既定は 31。定義に誤りがあっても成功の応答で、`issues` に載せ、`steps` と `plans` は空にする。`enabled` と `stoppedTriggerIds` は、`job_set` と同じ。`jobId`・`currentVersion`・`enabled` は、定義を読めないときには無い。`timeoutSeconds` は、上限の無いステップには無い。`truncated` は、`plans` を件数の上限で切ったかどうか。
- `job_operate {workspaceId, jobId, action}` → `{ok, cancelledRunCount?}` … `action` は `enable`・`disable`・`delete`・`cancelWaiting`。`enable` は、止めたきっかけも再開する。`cancelWaiting` は、[まだ始まっていない実行をまとめて中断し](../platform/jobs.md#待っている実行のまとめ取り消し)、その件数を `cancelledRunCount` で返す。`delete` は、使っているジョブがあれば、ジョブと場所を示して `-32000`。
- `job_export {workspaceId}` → `{bundle}` … [書き出し](../platform/jobs.md#書き出しと読み込み)。
- `job_import {workspaceId, bundle}` → `{calendars:[{calendarId, version, added}], resources:[{name, version, added}], jobs:[{jobId, version, added}], warnings}` … 読み込み。`added` は、加えたか（真）、同じ内容で登録済みだったか（偽）。内容の違うものがあれば、種類・ID・今の版を 1 行 1 件で示して `-32009`。

`definition` と `bundle` には JSON のオブジェクトをそのまま渡す（文字列にしない）。`version` は書き換えの元にした[版](../platform/jobs.md#登録と版)で、省けば新しい登録になる。`issues` と `warnings` の要素は `{place, reason}`。定義と `bundle` の誤りは `-32602` とし、`場所: 理由` を 1 行 1 件で、すべて示す。`scheduledAt` は、きっかけのカレンダーのタイムゾーン（無ければ Mac）のオフセットが付いた ISO 8601。

### ジョブの起動と実行の動詞

できる操作と、その結果は [jobs](../platform/jobs.md#運用操作) にある。今の状態でできない操作は `-32000`、宛先のジョブ・予定の回・実行が無ければ `-32004`。受け取る日時は、UTC オフセットの付いた ISO 8601（`2026-12-23T09:00:00+09:00`）。応答の日時は、予定の回ならカレンダーのタイムゾーン（カレンダーが無ければ Mac のタイムゾーン）、実行なら UTC で書く。

予定の回は `workspaceId`・`jobId`・`triggerId`・`scheduledAt`（元の予定日時）の組で、実行は `runId`（UUID の文字列）で指す。`jobId` は `workspaceId` と一緒にだけ渡せる。ジョブの ID は workspace ごとに決まるため。`workspaceId` と `jobId` をどちらも省ける動詞では、省くとすべてのジョブが対象になる。

- `job_plan_list {workspaceId?, jobId?, days?}` → `{plans:[{workspaceId, jobId, triggerId, scheduledAt, startsAt, status}], truncated}` … [先の予定](../platform/jobs.md#予定の一覧)を、起動日時の順に返す。`days` は今からの日数で、1〜366、既定は 7。`status` は、`planned`（起動を待っている）・`held`（保留）・`skipped`（スキップ）・`started`（先行起動した）。1000 件を超えた分は省き、`truncated` を真にする。
- `job_plan_operate {workspaceId, jobId, triggerId, scheduledAt, action}` → `{ok, runId?}` … `action` は `hold`・`release`・`skip`・`runNow`。`release` は、保留の解除と、スキップの取り消し。先行起動と、起動日時を過ぎた保留の解除で実行が始まると、`runId` を返す。
- `job_plan_reschedule {workspaceId, jobId, triggerId, scheduledAt, startsAt}` → `{ok}` … 起動日時を `startsAt` に変える。
- `job_start {workspaceId, jobId, params?}` → `{runId}` … ジョブを起動する。`params` は、[ジョブが宣言したパラメータ](../platform/jobs.md#ジョブの項目)の名前と値のオブジェクト。
- `job_emit {workspaceId, event, payload?}` → `{triggers:[{jobId, triggerId, result, runId?, reason?}]}` … [イベント](../platform/jobs.md#できごとによる起動)を workspace へ送り、その名前を待つきっかけごとの結果を返す。無効のジョブのきっかけも含む。待つきっかけが無ければ、`triggers` は空になる。`event` は、定義の[イベントの名前](../platform/jobs.md#定義)に使えるものだけで、ほかは `-32602`。`payload` は JSON の値で、262144 バイト、入れ子 64 段まで。`result` は、`accepted`（起動した。順番待ちを含む）・`pending`（まとめて起動するために待つ）・`skipped`（前の実行が終わっていないので見送った）・`closed`（時間帯の外か休業日）・`notMatched`（`when` に合わない）・`stopped`（起動を繰り返しすぎて止めてある）・`disabled`（ジョブが無効）・`failed`（`when` の計算の誤り）。起動した実行か、見送りを残した実行があれば `runId`、`stopped` と `failed` には `reason` が付く。
- `job_run_list {workspaceId?, jobId?, before?, limit?}` → `{runs:[…], nextBefore?, waitingRunCount}` … 実行の要約を、[受け付けの新しい順](../platform/jobs.md#一覧と詳細)に返す。`limit` は 1〜500、既定は 50。続きがあれば `nextBefore` が付き、次の呼び出しの `before` に渡す。`waitingRunCount` は、対象のジョブ全体の、まだ始まっていない実行の数で、ページの区切りによらない。要約は `{runId, workspaceId, jobId, status, reason?, triggerKind, triggerId?, acceptedAt, startedAt?, endedAt?, carriedOver, waits}`。`waits` は、始められない理由の `{stepId?, cause, resources?}` の配列で、`cause` は `previousRun`（前の実行の終わり）か `resources`（リソースの空き）。`carriedOver` は、始まる前かステップの間で待っているときに Orbe の終了をまたいだ実行で真になる。
- `job_run_get {runId, full?}` → `{run, waitingRunCount}` … 実行の詳細。要約に `caller?`（呼んだ実行とステップの `{runId, stepId}`）・`directory?`・`worktree?`・`artifacts`・`params?`・`paramsBytes`・`payload?`・`payloadBytes?`・`cancelRequested`・`steps` を足した形。`params`（起動のときに渡した値）と `payload`（きっかけの付帯情報）は、それぞれ、JSON にして 16384 バイトに収まるか、`full` が真のときだけ返す。`paramsBytes` と `payloadBytes` はその大きさ。`paramsBytes` は常に、`payloadBytes` は付帯情報があれば常に返す。`steps` は `{stepId, status, allowFailure, mark?, reason?, forced, exitCode?, calledRunId?, conversationId?}` の配列。`allowFailure` は定義の値で、これが真のステップの失敗は、実行全体の失敗に数えない。`mark` は、ステップに付けた操作で、`hold`（保留）・`skip`（スキップ）・`succeed`（強制正常）。`forced` は、強制正常で成功にしたステップで真になる。`reason` は、終わった理由のほか、[利用枠の回復を待っている](../platform/jobs.md#一覧と詳細)ことを示す。`worktree` は、[専用の worktree](../platform/jobs.md#専用の-worktree) を作った実行の `{path, branch, baseCommit, state, note?}`。`baseCommit` は元にしたコミット、`state` は `creating`・`ready`・`removing`・`removed`・`kept`（消さずに残した）・`missing`（残した後に無くなった）。終わった実行の `ready` と `removing` は、[片付け](../platform/jobs.md#作業場の片付け)が済んでいないことを示し、フォルダはこの後に消えることがある。`note` は残した理由などの覚え書き。保存した定義を読めない実行は、`steps` の代わりに `error` を返す。`waitingRunCount` は、同じジョブの、まだ始まっていない実行の数。
- `job_run_wait {runId, timeoutMs?}` → `full` を省いた `job_run_get` と同じ応答 … 実行が、終わるか、確認待ちになるまで[待つ](../platform/jobs.md#完了待ち)。時間が過ぎると、`timedOut: true` を足して返す。`timeoutMs` の既定は 1 時間、上限は 24 時間。待っている間に実行が履歴から消えると `-32004`。
- `job_run_log {runId, stepId?, attempt?, tailBytes?}` → `{attempts:[…], truncated}` … [ステップを動かした記録](../platform/jobs.md#ログの参照)を、古い順に返す。`attempt` は `stepId` と一緒にだけ渡せる。その実行に無い `stepId` と、記録が残っていない `attempt` は `-32000`。`tailBytes` は、出力 1 つにつき返す末尾の大きさで、1〜262144、既定は 16384。応答が大きくなりすぎるときは、古い記録を省き、`truncated` を真にする。記録は `{stepId, attempt, startedAt, endedAt?, succeeded?, reason?, exitCode?, conversationId?, stdout?, stderr?, json?, jsonBytes?}` で、動いている間は `endedAt` と `succeeded` が無い。`stdout` と `stderr` は `{text, truncated, savedBytes}`。`truncated` は先頭が欠けていること、`savedBytes` は保存してある大きさを示す。`json` は、`tailBytes` に収まるときだけ返す。
- `job_open_conversation {runId, stepId?}` → `{ok, runId, stepId, conversationId, tabId}` … [ジョブの会話](../platform/jobs.md#会話を開く)のタブを選ぶ。タブが無ければ作る。応答の `runId` と `stepId` は、開いた会話のステップを指すので、`subjob` で呼んだ実行の会話を開いたときは、渡した値と違う。`focus_tab` と同じく、別の workspace のタブなら activate を伴い、Orbe を前面には出さない。開ける会話が無ければ `-32000`。
- `job_step_operate {runId, stepId, action}` → `{ok, resetStepIds}` … `action` は `hold`・`release`・`skip`・`forceSucceed`。`resetStepIds` は、強制正常で未着手に戻したステップ。
- `job_rerun {runId, stepIds?}` → `{ok, resetStepIds}` … 途中からやり直す。`stepIds` を省くと、失敗（`allowFailure` のステップの失敗を除く）か中断で終わった[すべてのステップ](../platform/jobs.md#実行とステップへの操作)から。空の配列は `-32602`。
- `job_cancel {runId}` → `{ok}` … 実行の中断を求める。動いているステップが止まるのを待たずに応える。止まったことは `job_run_wait` で確かめる。

### ハーネスタブに対する動詞の分類と検証順

`tabId` を扱う動詞のハーネスタブへの振る舞いは次のとおり。

| 区分 | 対象動詞 | 振る舞い |
|---|---|---|
| 共通・許可 | `list_tabs`, `read_conversation`, `focus_tab`, `close_tab`, `open_file`, `open_diff` | 両形態を許可。`list_tabs` は `kind: "harness"`・`title`（画面と同一の表示名）・`cwd`（休眠中は選択再結合前の保存キャッシュ値）・`agentState`（接続済みは投影状態語、未接続／休眠は `null`）・`agentSessionId: null` を返す。`open_file` / `open_diff` のみ休眠ハーネスに対して検証前に読み取り専用で DB 正本 `cwd` を参照し（未発見・利用不可／破損時はキャッシュ `cwd`）、失敗時は無副作用、通過後に再結合・正本連収束を行ってから正本連のエディターを開く（`cwd` 省略の `spawn` / `spawn_agent` / `resume_agent` も休眠中は保存キャッシュ値を用いる） |
| イベント待機 | `wait_for_event` | 種別を問わず `event.tabId` と値一致（ハーネスタブは `agent_state`〔`sessionId` なし、膠着・親ターン失敗の固定文言 `message` は現在 UI 言語〕・`title`・`tab_closed` を発火し、`pwd` は発火しない） |
| 端末専用・明示拒否 | `get_tab_text`, `send_text`, `send_key`, `prompt_agent`, `completion_accept` | `-32000 "tab is not a terminal"`（状態変更・通知・待機登録なし） |
| 端末専用・無応答無視 | `completion_update`, `completion_end` | 無応答で破棄 |

端末専用（応答あり）5 動詞の検証順（前段の封筒・未知キー検証の後）は経路別に次のとおり。

- `prompt_agent`: ① 制御キュー上で `tabId`・`text` の必須／型および `timeoutMs` 値域検証（`-32602`）→ ② 終了中でないことの確認（`-32000 "application is terminating"`）→ ③ タブ存在解決（`-32004`）→ ④ 端末本体要求（`-32000 "tab is not a terminal"`）
- `get_tab_text` / `send_text` / `send_key`: ① 終了中でないことの確認（`-32000 "application is terminating"`）→ ② 全引数の型検証（`-32602`）→ ③ タブ存在解決（`-32004`、`tabId` 欠落を含む）→ ④ 残余必須引数／値検証（`-32602`、`send_key` は `key` の値検証を含む）→ ⑤ 端末本体要求（`-32000 "tab is not a terminal"`）→ ⑥ `get_tab_text` だけ、起動済みのタブかの確認（`-32000 "tab is dormant (no screen)"`）
- `completion_accept`: ① ウィンドウの確認（`-32000 "no window"`）→ ② 全引数の型検証（`-32602`）→ ③ タブ存在解決（`-32004`、`tabId` 欠落を含む）→ ④ 端末本体要求（`-32000 "tab is not a terminal"`）

`list_workspaces` の `tabCount` / `activated` / `dormantAgentCount` は両形態を含める。`activate_workspace` は全タブ ID を返しつつ隠れハーネスタブは休眠を維持する。`spawn_agent` の起動対象と既定解決は外部 CLI に限定し、`default-agent` が `"harness"` の場合は外部 CLI 先頭へフォールバックする。

## 境界

- get_tab_text / send_text / send_key は**起動済みのタブと、動いている端末に[つなぎ直した](../platform/persistence.md#動いている端末との照合)タブにのみ作用**する。そのタブを 1 度でも表示したかは条件ではない。休眠のタブでは、get_tab_text はエラー（`tab is dormant (no screen)`）、send 系は no-op。シェルが起動する前か、表示したタブの画面が戻る前に送った入力は、待たせて、起動した後か画面が戻った後に届ける（[捨てる場合](../terminal/core.md#端末の状態)がある）。端末が[入力を受けない状態](../terminal/core.md#端末の状態)のときと、シェルが終わった後は、send 系は no-op。[シェルを失ったタブ](../terminal/core.md#端末ホストが終わったとき)のうち、前面の workspace で選んでいるタブはすぐに開き直すので、送った入力を待たせて新しいシェルに届ける。ほかのタブは、開き直すまで no-op。
- **制御 API がタブを作るとき（`spawn` / `spawn_agent` / `resume_agent`）は、対象が背景 workspace でもその場でシェルを起動する**——前面化はせず、[画面の部品](../terminal/core.md#端末と画面の部品)も作らない。作れと言われた 1 枚をすぐ駆動できないと、返した tabId が「読めず届かない ID」になるため。前面化したいときは `focus_tab` / `activate_workspace` が明示的に担う。
- `select: false` の `spawn` が開くタブも同じくその場でシェルを起動するが、**前面の workspace でも選ばない**（隠れタブとして起こす）——人が見ているタブを、裏の検証などで奪わないため（[workspace](../platform/workspace.md)）。
- 背景workspaceで明示的に作成したタブは、その1枚だけをactivatedにするため、owner workspaceのcomputedな `activated` もtrueになる。ただし `activeWorkspace`・表示タブ・focus・MRUは変えず、同じworkspaceの休眠タブは休眠のまま残る。作成したタブの状態報告はAttention一覧・メニューバーのピル・通知音へ即時に出る。`wait_for_event` は表示集合に関係なくイベント自体を扱う。
- 既存タブを起こす順番は [workspace](../platform/workspace.md) が持つ。永続復元直後はアクティブ workspace の選択中タブが即時に起き（ハーネスタブは会話 DB へ再結合）、隠れ**端末**タブが順次起きる（隠れハーネスタブは選択まで休眠を維持）。背景 workspace のタブは、動いている端末につなぎ直したものを除いて、ID を持つが休眠のままで、`activate_workspace` で前面化すれば選択中タブと隠れ端末タブが起きる。復元で休眠 workspace のシェルを一斉に起こさないための遅延であり、明示的に 1 枚作れという要求には及ばない。
- 待てるのはイベント（上記 4 種）だけで、**生の PTY 出力は待てない**（エージェントの応答待ちは `prompt_agent`、シェルのコマンド完了待ちは get_tab_text ポーリングで代替する）。

## libghostty 経路

テキスト注入・キー注入・テキスト取得は、タブの端末（→ [terminal/core](../terminal/core.md#端末と画面の部品)）を通す。注入する文字とキーは、端末ホストが libghostty-vt で[変換する](../terminal/host.md#画面側との分担)。画面の文字は、画面が戻った端末では libghostty の C API で、画面の部品が無い端末と画面が戻っていない端末では端末ホストから読む。タブの変化と閉鎖は制御キューで seq を振られて履歴に積まれ、socket 待機者へ配信される。

## MCP ブリッジ

`orbe-mcp` 実行ターゲット（GhosttyKit/AppKit 非依存）。MCP stdio を喋りツール定義を保持し、tools/call を control.sock へ転送する薄い層——ツールの反復に Orbe 本体の再ビルド/再起動が要らない。応答は、中身を変えずに、キーを名前の順に並べて整形した JSON で本文に出す。`tools/list` の応答も、キーを名前の順に並べ、起動のたびに同じ内容を返す。小数も、引数と応答のどちらでも、書かれた値のまま渡す。control のエラーは code を落として `isError` の文言に畳む（ツール説明はコード番号でなく文言で案内する）。引数の入れ子が深すぎるか、数が範囲の外のときと、応答の前に制御チャネルの接続が切れたときも、理由を `isError` で返し、次の呼び出しに応える。要求の行そのものを JSON として読めないとき（対にならないサロゲートのエスケープ、`Double` の上限を超える数、512 段を超える入れ子など）は、応答せずに次の行を読む。ツール説明が導線を持つ——エージェントに問うなら `prompt_agent`、生の入力は `send_text`＋`send_key`、特殊な待ち（`spawn_agent` に `prompt` を添えて起こした後の結果待ちなど）だけ `wait_for_event`。codex への最初の入力は、起こした直後のタブへ送らず `spawn_agent` の `prompt` に添える。

`initialize` の応答には、できることと、ジョブの定義を書く前に `job_guide` を読むことの案内（`instructions`）を付ける。codex の AI は、ツールを検索するまでツール名も見えず、この案内でジョブのツールがあることを知る。ツールを公開しないとき（デーモン経由の codex）は、案内も付けない。

待つだけのツール（`wait_for_event`・`job_run_wait`）の応答を待つ間も、ほかの呼び出しに応える。実行の終わりを待ちながら、その実行を参照し、中断できる。`job_run_wait` の既定の 1 時間は、CLI がツールの応答を待つ上限より長い。上限を過ぎると、実行が続いていても呼び出しだけが失敗するので、ツールの説明で、上限より短い `timeoutMs` を渡して繰り返すよう案内する。ほかのツールには、受け取った順に 1 件ずつ応える。標準入力が閉じた後は、受け取った呼び出しのすべてに応えてから終わる。

ツールのうち、状態を変えず（Orbe の状態もファイルも書かず、プロセスも起こさない）、タブの画面・コマンドの出力・エージェントの発言・起動のときに渡された値を返さないもの——workspace・タブ・agent の一覧と寿命ログ、ジョブ・予定の回・実行・カレンダー・リソースの一覧、ドライラン、定義の書き方——は MCP の注釈 `readOnlyHint: true` を持ち、ほかのツールは注釈を何も持たない。注釈で承認の要否を決めるクライアント（codex）は、`readOnlyHint` を持つツールの呼び出しに承認を求めない。`readOnlyHint` の無いツールでも `destructiveHint` と `openWorldHint` がどちらも偽なら承認を求めないので、状態を変えるツールに事実どおりの注釈を付けると、その呼び出しへの承認が消える。状態を変える呼び出しへの承認を保つため、申告するのは状態を変えないことだけにする。読むだけでも、どの workspace の中身も返すものは、承認を求めるままにする。タブの画面を返す `get_tab_text`、エージェントの発言を返す `wait_for_event`、監視コマンドが失敗したときのエラー出力を返す `job_get`、起動のときに渡された値を返す `job_run_get` と `job_run_wait`、コマンドの出力とエージェントの発言を返す `job_run_log` が当たる。

第 1 引数が `--relay` の場合（`orbe-mcp --relay <socketPath>`）は、`control.sock` の解決と `codex` の位置引数判定を一切行わず、stdio と指定された Unix ドメインソケット間の常設 1 接続の透過双方向バイト中継として動作する。`stdin` EOF ではソケットの書き込み側を `shutdown(SHUT_WR)` して残りの応答を `stdout` へ書き切り、上流・下流の I/O エラー（`stdout` の `EPIPE` を除く）は stderr へ出して終了コード 1、引数不正は終了コード 2 で終了する。ハーネス実行層の 5 ツール MCP サーバーへの接続に用いる（→ [agent/harness](../agent/harness.md#mcp-透過中継とソケット契約)）。

`orbe-mcp` は `.app` に同梱し、端末タブのエージェントへはエージェントプラグインが、ハーネスの会話の CLI へは Orbe が直接渡す。

端末タブには `ORBE_MCP_BIN` で同梱の `orbe-mcp` の絶対パスを渡す。配布プラグインのシムは、同じチャネルの Orbe のタブではそのパスから起動し、それ以外ではツールを公開しない（[エージェントプラグイン](../agent/plugin-package.md)）。これにより、利用者の `PATH` の順序にかかわらず、claude・codex・agy はタブの Orbe に対応するブリッジを使用できる。[デーモン経由の codex](../agent/plugin-package.md#デーモン経由の呼び出しの判定) にはツールを公開しない。ブリッジは受け取った環境変数から [`orb` と同じ規則](cli.md#文脈解決)で接続先を決める。

ハーネスの会話では、ACP のセッションへ送る MCP サーバーの 1 つ `orbecontrol` として、同梱の `orbe-mcp` の絶対パスと、その会話を動かしている Orbe の `ORBE_SOCK`、ジョブが作った会話なら `ORBE_JOB_WORKSPACE` を渡す（[agent/harness](../agent/harness.md#orbe-の操作orbecontrol)）。プラグインの有無やチャネルに左右されない。引数を渡さないので、codex のデーモンの判定も掛からない。

[`scripts/orbe-mcp.sh`](../../../scripts/orbe-mcp.sh) は開発用の道具で、Orbe を再起動せずにツールを試すためにある。MCP クライアントへこの絶対パスを stdio サーバーの起動コマンドとして登録すると、毎回 `swift build` を通してから exec する（stale バイナリが別チャネルの socket を掴まないため・[channel](../platform/channel.md)）。接続先 control.sock は app と同じ規則で `ORBE_STATE_DIR` を honor するため、隔離インスタンスと bridge を同じ `ORBE_STATE_DIR` で起こせば、その隔離インスタンスを MCP で駆動できる。

## 開発検証

制御 API の導通は `swift test` のプロセス境界のテストが担う。テストプロセス内に、実物の `SessionController` と `WindowController` を受け手とした `ControlServer` を立て、外部プロセスの `orbe-mcp` / `orb` から駆動して assert する。「タブで実際に実行された」ことは、コマンド行の中で 2 つのリテラルに割った目印（`echo L4D""ONE_<id>`）を送り、連結された `L4DONE_<id>` が `get_tab_text` に現れるまでポーリングして見る——連結形はシェルが引用符除去を評価した出力にしか現れないので、プロンプトの描画挙動に依らない。`.app` の起動経路と `AppDelegate` の配線はその外側で、隔離した使い捨てインスタンスを起こす `sandbox-run`（`.claude/skills/`）が同じ形の煙探知を通す。再起動の orchestration も制御 API の外側に置く——socket はアプリと心中するため、自己再起動は循環になる。

CLI は `orbe-mcp`（MCP ブリッジ）・`orb`（ユーザー/AI 向け操作 CLI・[cli](cli.md)）。どちらも `.app` に同梱される。
