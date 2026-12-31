---
title: エージェントセッションの寿命ログ
description: 同一性（CLI 名 + session_id）の始まりと終わりを追記型の agent-sessions.jsonl に記録し、消えたタブを休眠チケットとして戻せるようにする
updated: 2026-12-31
---

# エージェントセッションの寿命ログ

エージェントタブが外部要因——子プロセスの死・kill・クラッシュ——で閉じても、resume に要る同一性（CLI 名・session_id・どの workspace の・どの cwd で）を失わないための記録。Orbe は「プロセスが死んだタブ」を「人が exit したタブ」と区別なく即座に消し、直後の保存で [workspaces.json](persistence.md) からも消す。この挙動は変えず、**同一性の寿命**を別の追記型ログに記録して、そこから戻せるようにする。

守るのは同一性だけで、素のシェルタブ・明示タイトル・タブの並び・ウィンドウサイズは対象外。同一性として扱う `session_id` は[再開できるセッション ID の規則](../agent/launch.md#会話の再開の組み立て)を満たす値に限られ、`session_id` を報告しない CLI のタブや有効な `session_id` を持たないタブは同一性を持たないので記録されない。

## 記録するもの

単位は**タブではなく同一性**（command + session_id）。同一性が始まった時と終わった時に 1 行ずつ書く。

- `opened` … タブが resume できる同一性を**得た瞬間**。新規起動なら hook の初回報告で session_id が付いた時、休眠チケットの起床なら resume を実行した時、`/clear` 等で session_id が切り替わった後の新 id。
- `closed` … その同一性が**終わった時**。終わり方（`origin`）は 5 値。
  - `agent` — エージェント自身が終えた。hook の `clear` 報告、または同一タブ内での session_id の切替（旧 id に `closed(agent)`、新 id に `opened`）。hook が終了理由を渡す CLI では `reason`（claude の SessionEnd が渡す `clear` / `logout` / `prompt_input_exit` / `other` 等）を添える。
  - `gesture` / `process` / `controlAPI` — 同一性を持ったままタブが外れた。人のジェスチャ（⌘W・タブ行の中クリック・workspace パレットからの workspace 削除）／プロセス終了（シェル exit・kill・クラッシュ）／制御 API（`close_tab`・`remove_workspace`）。休眠チケットのまま外れた場合も同じ。`process` は、シェルが終わってタブが[残ったとき](../terminal/core.md#タブと端末を閉じる)と、端末の[起動に失敗した](../terminal/core.md#端末の状態)ときにも付く。タブは会話を持たなくなるので、後で閉じても行は増えない。
  - `unresolved` — 休眠チケットの起床で resume を組み立てられず（未対応の CLI 名、または CLI 未検出かつカスタム起動コマンド未設定）、Orbe が素のシェルとして起こした。
- `closed` だけが `title`（閉じた時点のタブ表示名。[chrome](../chrome/chrome.md) のタブバーと同じ導出）を持つ。`orb session` と制御 API の利用者がセッションを見分ける手掛かりは閉じた時点の名前であり、`opened` の時点は既定名しか無いため。[閉じた会話 パレット](../palette/closed-agents.md)は CLI の記録から会話名を読むので、このタイトルは記録を読めないときのフォールバックとしてだけ使う。タイトルは同一性の属性ではなく閉じた時点のコピーで、途中の変更履歴は持たない。

`opened` があって `closed` が無い同一性が「今生きている」。1 つの `opened` に `closed` は高々 1 つで、例外は 2 つある。

- 休眠チケットが起床できずに `unresolved`、または休眠のまま外れて `gesture` / `controlAPI` で終わる場合は、`opened` を挟まない `closed` が続く（復元して起こさずに閉じる、を繰り返せば何本でも。チケットは復元で戻った時点では起きておらず、`opened` は起床時にしか付かないため）。
- Orbe が hook の報告を反映した直後に落ちると、[同じ報告がもう一度届き](../agent/notify.md#まとめて届いた報告)、その報告で書いた `opened` と `closed` の行が、同じ内容でもう一度並ぶことがある。[閉じた会話の一覧](../control/cli.md)は、同じ会話の行がいくつあっても、最後の `closed` だけを 1 件として出す。

書かないもの: 同一性が既に終わったタブを閉じても行は増えない。session_id 不明のまま閉じたタブは記録しない。`claude -p`・`codex exec`・`codex review` の会話は、[報告が届かない](../agent/notify.md#orbe-report-agent-state-の契約)ので記録しない。**アプリ終了と、端末ホストが落ちたときは書かない**——タブは休眠チケットとして残るので失われていない（端末ホストが落ちたとき → [terminal/core](../terminal/core.md#端末ホストが終わったとき)）。このため、再開すると、`closed` を挟まずに `opened` がもう 1 行付く。端末ホストにつながっていない間は、休眠チケットを[起こさない](workspace.md#保持切替)ので、`opened` も `unresolved` も付かない。復元でも書かない——チケットを足すだけで、起床時に `opened` が付く。[動いている端末につなぎ直した](persistence.md#動いている端末との照合)ときも書かない——同じ同一性が続いているため。

## どこで決め、どこで書くか

同一性の遷移を起こせるのは**タブだけ**。報告（hook の報告と[端末への状態の通知](../agent/notify.md#端末への状態の通知)）の適用・休眠チケットの起床・シェルが無いままタブが残る（終了と起動の失敗）・store から外れる、の 4 つの入口で、タブが「何が始まり／終わったか（同一性・origin・reason・時刻）」を決めて上位へ通知する。タブが store から外れる経路——⌘W・プロセス死・`close_tab`・workspace 削除——はすべて store の 1 つの口を通り、その口が**配列から外す前に**タブへ origin を告げる。workspace 削除に固有の記録処理は無く、削除の経路が gesture / controlAPI を名乗って同じ口を通る。

記録——所属 workspace の名前と rootPath・cwd・タイトルの付与とファイル追記——は `SessionController` が担う。タブは上位（workspace）を知らない一方向参照を守るため。

## ファイル

state dir（[persistence](persistence.md) と同じ場所。チャネル別・`ORBE_STATE_DIR` 追従）の `agent-sessions.jsonl`。1 行 1 イベントの JSON を追記のみで書き、時刻は UTC・ミリ秒精度の ISO 8601。hook の報告で始まり・終わった行の時刻は、[報告の時刻](../agent/notify.md#報告の時刻)で、ほかはタブが通知した時刻。Orbe が受け取れなかった間の報告は後からまとめて記録するので、行の並びは記録した順で、時刻の順とは限らない。`sessionId` ごとの「最後のイベント」は、最後に記録したイベントを指す。行の形は制御 API の [`session_log`](../control/api.md) が返す 1 要素と同一で、`sessionId` は再開できるセッション ID の規則を満たす値に限られ、`origin` / `reason` / `title` は `closed` にだけ現れる（規則外の `sessionId` を持つ行や、`opened` にこれらが付いた行は読めない行として読み飛ばす）。

保持は 30 日。起動時に、時刻が 30 日より前の行を落として原子的に書き直し、5MB を超える場合は、先に記録した行から落とす（変化が無ければ書き直さない）。書き込み失敗はタブ操作を止めない。Orbe プロセスが唯一の書き手で、起動時に読んだ結果に以後の追記を積んだものをメモリに保つ——⇧⌘T パレットと `restore_sessions` はメモリを読み、`session_log` はファイルを読む。同一プロセスが唯一の書き手なので両者は一致する。

## 復元

復元は「閉じた同一性を、それが属していた workspace に休眠チケットとして足す」1 種類だけ。起動時復元と同じチケットで、起床（materialize 開始）時に resume が解決される。持ち込むのは cwd と同一性だけ——明示タイトルは付かず、位置は[新しいタブと同じ](../chrome/chrome.md#タブの並びと新しいタブの位置)になる。workspace は rootPath で照合し、無ければログの名前・rootPath で作り直す（workspace ごと失った場合こそ災害の本体で、作り直しは安く可逆）。既に同じ session_id のタブ（live／休眠）があればスキップし、今あるものを消す操作は無い。復元されたものは「閉じたまま戻っていない」の導出から自然に外れる。

入口は 3 つ。人が 1 件ずつ戻すのは [⇧⌘T パレット](../palette/closed-agents.md)、多数を一度に戻すのは制御 API の [`restore_sessions`](../control/api.md)（[orb session](../control/cli.md) と MCP から）。復元でアクティブ workspace に足したチケットは、[layout](../chrome/layout.md) の規律どおり次の選択操作に続いて順次起床し（起動復元と同じ）、背景 workspace に足したものはその workspace のアクティブ化で起きる。ただしアクティブ workspace が空表示だったなら、見えないタブを作らないよう、足したチケットを選んで見せる（そこで起きる）。
