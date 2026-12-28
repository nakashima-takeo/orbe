---
title: workspace
description: 名前付きコンテナの保持・切替・keep-alive、workspace の ID とタブの番号、リポジトリに依らない常設の Home とその専用フォルダ、workspace の場所がハーネスの信頼の根拠になること、workspace 毎の設定上書き。切替・作成の UI は palette/workspace が持つ
updated: 2026-12-28
---

# workspace

プロジェクトごとにタブ・作業ディレクトリ・設定を分けて持つ、名前付きコンテナ。1 ウィンドウが複数の workspace を束ね、画面に載るのは常にアクティブな 1 つだけ。切替・作成・改名などの UI は [workspace パレット](../palette/workspace.md) が持ち、この文書はコンテナとしての意味論を持つ。

host 所有。ドメイン状態（workspace 配列とアクティブ index と、Home を指す値と固定のタブの組）の実体は Foundation 純粋型 `SessionStore` が所有し、配列 CRUD・選択の規則・MRU 退避先選定はその純メソッド経由で行う。`WindowController` は store を持つ薄いコーディネータで、ビュー mount/reparent・focus・chrome 投影・タブの番号の採番・永続・制御チャネルを担う。タブ閉鎖・選択のような危険な操作は store が「決定（outcome）」を返し、controller がビュー副作用を実行する——判断と副作用を分けてテスト可能に保つ形。

起動時は default（root はホームディレクトリ）と [Home](#home) の 2 つ、または永続からの復元に Home を保証したもの（→ [persistence](persistence.md)）。workspace は root path を持つ。worktree パレットで新しいブランチを作れたときのベースを「前回」として workspace ごとに覚え、次の作成で最初に選ぶ（→ [worktree](../palette/worktree.md)）。書くのはウィンドウだけで、パレットは読むだけ。

## workspace の ID

workspace は ID を 1 つだけ持つ。UUID で、workspace の間で一意、起動をまたいで変わらず、改名・root の変更でも変わらず、使い回さない。[制御 API](../control/api.md#宛先-id)・MCP・`orb` の宛先も、保存データが workspace を指すのに使うのも（Home・ハーネスの会話・workspace 固有の設定）、この ID——種類が 1 つなので、外で書き留めた ID と保存データが指す ID が食い違わず、再起動の後に古い ID が別の workspace に当たることが無い。保存（[persistence](persistence.md)）から復元するとき、同じ ID を持つ workspace が 2 つ以上あれば、先の 1 つが元の ID を保ち、後ろには新しい ID を振る（制御から後ろの workspace に届かなくなることを防ぐ）。

## タブの番号

タブは番号を 1 つだけ持つ。端末タブとハーネスタブを 1 つの列で数える正の整数で、state ディレクトリの中で一意、起動をまたいで変わらず、使い回さない。[制御 API](../control/api.md#宛先-id)・MCP・`orb` の宛先も、タブのシェルに渡す `ORBE_TAB` も、この番号。閉じたタブの番号も、強制終了の直前に作ったタブの番号も、ほかのタブには付かないので、外で書き留めた番号やシェルが覚えている番号が、別のタブに当たることが無い。

- 番号は `orb tab send 12 …` のように手で打つので、UUID でなく整数にし、番号を飛ばさずに 1 ずつ進める。再起動しても 1 に戻らないので、桁は作ったタブの数に応じて増える。
- 起動時に復元したタブは、保存した番号を保つ。同じ番号のタブが 2 つ以上あれば、workspace の ID と同じく、先の 1 つが元の番号を保ち、後ろには新しい番号を振る。
- 新しく開いたタブのほか、閉じたセッションを復元したタブ（[closed-agents](../palette/closed-agents.md)・`restore_sessions`）と、会話を再開したタブにも、新しい番号を振る。
- [Home の固定のタブ](#home)も、同じ列から番号を取る。起動のたびと、接続が始まって交代するたびに新しく作るので、そのたびに番号が 1 つ進む。並びへ移ったタブは番号を保ち、ほかのタブと同じく保存される。
- 使い回さないために、最後に使った番号を[専用のファイル](persistence.md#tab-idsjson--最後に使ったタブの番号)に記録する。この記録が失われたか書けなかったときだけは、使用済みの番号の一部をもう一度使うことがある（範囲はリンク先）。

## 保持・切替

- **0 タブ（休眠）でもエントリを保持する。** 0 タブ workspace のアクティブ化（切替・復元・削除後の MRU 繰上げ）は空状態を表示し、シェルは自動起動しない。シェルの起こしは新規作成の明示動作にのみ残す。タブを 1 枚も持たない workspace を配列から削除することはない。
- 非アクティブ workspace の `WorkspaceTab` は保持され、materialize 済みの面（端末タブの surface・ハーネスタブのホスト面）は生存する（同一セッション内 keep-alive）。切替は前 workspace のビューを外して切替先を載せるだけで、keep-alive 済みなら再生成ゼロ。背景 workspace は載せず休眠する。
- アクティブ workspace では、**端末タブ**は、動いている端末に[つなぎ直した](persistence.md#動いている端末との照合)タブを除く全タブの画面の部品をウィンドウ階層に載せ、アクティブタブのみ可視・他タブは hidden にする——非アクティブな端末タブもフォーカスを待たず surface が起動して復帰でき、タブ切替が可視/非可視のトグルだけで済む（surface を再生成しない）。つなぎ直したタブの画面の部品は、[開くか入力を受けるまで作らない](../terminal/core.md#動いている端末へのつなぎ直し)。復元された**ハーネスタブ**は選択されるまで休眠を維持し、選択時（または検証通過後の `open_file` / `open_diff`）に会話 DB へ再結合して初めてウィンドウ階層に載る。
- 隠れタブ・背景 workspace・occluded ウィンドウの端末 surface は**描画のみ**停止する（端末状態・pty は前進。表示復帰時に 1 フレーム描画。可視性同期の契約は [terminal/core](../terminal/core.md)）。
- アクティブ化では選択中の可視タブを即時 materialize（端末は mount、復元ハーネスは会話 DB 再結合）し、起動前の隠れ**端末**タブは後続 runloop tick で 1 枚ずつ起こして mount する——1 turn で N 個の surface を同期生成しないため。起動前の隠れ端末タブも最終的に必ず mount され surface が起動する不変は保つ（resume 起動も走る）。復元された隠れハーネスタブはこの自動起床の対象外で、選択まで休眠を維持する。その mount の途中で別 workspace へ切り替えたら進行中バッチは破棄し（孤児 mount を防ぐ）、次のアクティブ化で再 mount する（冪等）。
- タブはセッション内だけの `activated` を持ち、中身（端末タブのシェル・ハーネスタブの会話）の起動を始める直前と、端末タブを[動いている端末につなぎ直した](persistence.md#動いている端末との照合)ときに true となる。`activated` が表すのは中身が起動していることだけで、画面の部品（端末のビュー・ハーネスのホスト面）を作ったかどうかは、部品の有無で表す——別の事実なので、タブの印・Attention・件数の集計・`list_workspaces` は `activated` だけを読み、器に面を差すときだけ部品の有無も見る。端末タブの画面の部品は中身の起動に続けて作り（起動時に動いている端末の一覧を待つ間は、選んでいるタブの分だけを、起動より先に作る）、ハーネスタブはホスト面を初めから持つ。端末タブは起動を始めるときに復元 agent の resume 解決と起動指示の確定を行い（解決できないタブは素のシェルで起きる → [persistence](persistence.md)）、復元ハーネスタブは会話 DB への再結合を行う。workspace の `activated` は配下に activated タブが 1 枚以上あるかから導出する現在値で、0 タブまたは全タブ未 activated なら false。workspace 内には起動済みタブと休眠タブが混在でき、最後の activated タブを閉じれば残るタブがすべて休眠の workspace へ戻る。いずれも永続しない。タブの `activated` は、一度 true になると閉じるまで戻らない。例外は、端末ホストが落ちてシェルを失った端末タブで、起動前に戻る。
- 端末ホストが落ちると、シェルを失った端末タブは、すべての workspace で休眠に戻り、起動時の復元と同じ順に起きる——前面の workspace では選択中のタブをすぐに、隠れた端末タブを 1 枚ずつ、背景の workspace では前面にしたとき。選択と並びは変わらない（→ [terminal/core](../terminal/core.md#端末ホストが終わったとき)）。
- 背景 workspace へ新規タブを明示作成したときは、端末タブ・ハーネスタブともその 1 枚だけをオフスクリーンで即時 materialize する（新規起動ハーネスタブは背景 workspace や非選択でも即時起床する。初回入力があるときだけ接続も始める）。computed な workspace も activated になるが、既存の復元タブは起こさず休眠のまま保つ。永続復元や閉じたエージェント復元で追加した休眠ハーネスタブは選択時まで休眠のまま保持する（空の前面 workspace の選択になった場合のみ即時表示する）。通常の workspace 前面化は上記どおり選択中タブを即時 materialize し、隠れ端末タブを順次起こす。タブ単位の起床・再休眠を直接操作する公開 UI/API は持たない。
- 人が見ている workspace とタブを変えずに、裏でタブを起こす経路（`select: false` の [`spawn`](../control/api.md)）は、タブを**選ばずに**起こす。対象が背景 workspace なら上と同じく前面化せずにその 1 枚を起こし、前面の workspace なら隠れタブとして mount する（その workspace が何も出していなかった——空表示だった——ときだけは、見えないタブを作らないよう、選んで見せる）。
- workspaceの `active`（現在前面にあるか）と `activated`（起動済みタブがあるか）、`lastUsedAt`（前面で利用したMRU）は別の事実である。0タブworkspaceを前面化すると `active: true / activated: false` のままMRUだけを更新する。背景でのmaterialize、背景workspaceのtab close、前面workspaceを0tab化して空表示にするcloseではMRUを動かさない。一方、前面workspaceでtab close後も残存tabを表示し続ける場合は、新たなforeground useとしてMRUを更新する。
- 新規 workspace の root path は、作成フォーム経由では入力パス（clone なら clone 先）。制御 API `create_workspace` で rootPath を省略したときはホームディレクトリ。作成フォームの初期値も同じホームディレクトリで、両者は 1 つの既定を読む——今いる場所はたいてい既存の workspace の中にあり、新しい workspace の起点としては中立なホームが適するため。起動時の default の root（ホーム）はこの既定とは別の決定で、片方を変えてももう片方は変わらない。
- workspace の選択は「何も無い（空）／どのタブか」の 1 つの値で、空になるのはタブが 1 枚も無いときだけ。Home は[固定のタブ](#home)を必ず持つので、空にならない。選んでいるタブを閉じると右隣（末尾なら左隣、2 枚以上の[セグメント](../chrome/chrome.md#下段タブ行)の右端なら同じセグメントの左隣）へ移り、並びにほかのタブが無ければ固定のタブ、それも無ければ空になる。他のタブが閉じても選択は動かない。
- アクティブ workspace の最後のタブを閉じても、その workspace はアクティブに残り、0 タブの空状態（Home では [Home の画面](../chrome/home.md)）を出す（単一・複数 workspace 問わず。ウィンドウは閉じない）。背景 workspace の最後のタブが閉じても 0 タブのまま残す。
- パレットの詳細メニューからの削除は、アクティブ workspace なら最近使った他 workspace（MRU）を次のアクティブにし、背景 workspace なら現アクティブは不変。Home と最後の通常 workspace は消せない（下記）。workspace 削除時は（配下にハーネスタブが存在しない workspace を含めて）当該 workspace ID に紐づくハーネス設定 DB の孤立行（workspace 固有指示・プラグインの有効／無効の workspace 上書き）も回収し（→ [persistence](persistence.md#ハーネス設定の-db)）、その workspace のジョブも、履歴ごと消す（→ [jobs](jobs.md#削除したときに消えるもの)）。登録したジョブか動いているジョブがあれば、消す前に確認する（→ [jobs](jobs.md#workspace-とジョブを削除したとき)）。

## Home

リポジトリに依らない常設の workspace。通常の workspace とは別に必ず 1 つあり、表示名は「Home」（日英同じ）。root の専用フォルダは、[ハーネスの拡張カタログ](../agent/harness.md#拡張カタログと信頼制御)のユーザー層（すべての workspace に効く役割・スキル・外部 MCP サーバー・フック・プラグイン）の置き場を兼ねる。Home 以外の workspace を「通常の workspace」と呼ぶ。

- **一覧の側が 1 つを指す。** どれが Home かは、アクティブ workspace と同じく一覧が持つ 1 つの値（対象の workspace の ID）で表し、workspace 自身は自分の役割を知らない——「ちょうど 1 つ」を要素ごとの印で表すと 0 個や 2 個も表せてしまうため。
- **固定のタブを 1 枚持つ。** タブ行の並びとは別に、まだ何も送っていないハーネスの会話のタブを 1 枚だけ持ち、閉じられない。Home を指す値と組で持つので、固定のタブの無い Home も、固定のタブを持つ通常の workspace も表せない。選んでいる間は [Home の画面](../chrome/home.md)を出し、接続が始まるとそのタブは[番号](#タブの番号)を保ったまま並びへ移り、固定のタブは新しいものに替わる。固定のタブ自体は起動のたびに作り、Stash と入力欄の書きかけは[会話 DB](persistence.md#送信前の文) から復元する。
- **起動時の保証。** 復元（または新規の default 作成）の後に 1 回、「Home がちょうど 1 つあり、root が専用フォルダ」へそろえる。指す先の workspace があれば root だけを専用フォルダへ上書きし（名前・位置・タブは保つ）、指す値が無いか指す先が見つからなければ「Home」という名前の workspace を末尾に足し、固定のタブを選んだ状態で指す。active は動かさず、並びのタブも作らない。指す先が見つからず足し直したとき、同じフォルダを root に持つ既存の workspace は通常の workspace のまま残る——root の一致では、同じフォルダで作った通常の workspace と区別できないため。
- **専用フォルダ。** ホームディレクトリ直下の、チャネルごとに名前が決まるフォルダ（release は `~/orbe/`、dev は `~/orbe-dev/` → [channel](channel.md)）。`ORBE_STATE_DIR` で隔離起動したときは隔離先の `home/` を使い（[persistence](persistence.md)）、本物のフォルダに触れない。root は永続値ではなく毎起動導く値で、必ず決まる。フォルダは起動のたびに、復元より前に無ければ作る（復元したタブが、フォルダの無いまま起きないため）。作れなくても起動は続け、次の起動で再挑戦する。同じ名前のフォルダが既に在れば、Orbe が作ったものでなくてもそのまま Home として使い、中身は変えない。場所は設定で変えられないので、Orbe には既存のフォルダを避けた別の場所を決める術が無く、避けたい利用者はそのフォルダを改名する。
- **消せない・ディレクトリを変えられない・改名はできる。** 削除とディレクトリ変更の可否は SessionStore の 1 か所で判断し、パレットの詳細メニュー・ウィンドウの操作・[制御 API](../control/api.md) はそれに従う。削除を妨げる理由は 2 つ——Home であること、最後の通常 workspace であること（Home は数に入れない）。通常の workspace をすべて消して Home だけが残ると、新しく起こすタブがリポジトリに属さない Home の root で起きてしまうため。
- 他は通常の workspace と同じ——切替・タブ・設定上書きを普通に使える。

## 信頼の根拠

workspace の場所は、[ハーネスの信頼](../agent/harness.md#信頼の根拠と起動の条件)の根拠になる。一覧に載っている workspace（Home を含む）の場所と同じリポジトリでは、確認なしで CLI が起動し、`.orbe/` の定義も動く。自分で workspace を作ったことを、そのリポジトリを信頼する意思表示とみなすため。信頼の記録は作らず、一覧から導く。場所がフォルダとして実在しない workspace は、根拠にならない。

そのため、**workspace を増やすか場所を変える操作は、すべて信頼に効く。** 該当するのは次の 4 つで、この種の操作を足すときは、人の意思表示とみなせるかを確かめる。

- 作成フォーム
- 制御 API の [`create_workspace`](../control/api.md)
- 場所の変更（画面と `set_workspace_root`）
- `restore_sessions` が、該当する workspace の無いセッションを戻すために、workspace を作り直すとき

workspace の信頼だけを取り消すことはできない。この信頼は、workspace を削除するか場所を変えると、無くなる。

## 設定上書き（workspace 毎プロファイル）

各 workspace は、アプリ全体専用の 2 つ（[フォールバックの切替条件](config.md)）を除く全設定の上書きを 1 つの均一な設定層で持ち、永続する（→ [persistence](persistence.md)）。値の担体がスコープ非依存の単一型なので、gui.conf 経由の設定も、gui.conf を経由せず chrome へ直配信する設定（エージェントアイコン・タブタイトルフォント → [chrome](../chrome/chrome.md)）も、起動系が読む設定（デフォルトエージェント）も一律に上書きできる。空層は「上書き無し」へ畳む。

解決は global 層に当該 workspace の上書き層を重ねた**実効設定**（項目ごとに「上書き ?? global ?? 既定」。エージェントアイコンのマップだけは非 nil ならマップ全体を差し替える＝per-key マージしない）。反映は集約点 `applyActiveWorkspaceConfig()`（外観同期＋gui.conf 再生成＋状態アイコン更新＋右バー gate 再評価）が担い、アクティブ化（workspace 切替・起動復元・空 workspace アクティブ化）・初回起動・workspace 作成・設定パレット適用で呼ぶ——**画面に載るのは常にアクティブ 1 workspace のみ**なので、gui.conf 再生成＋全 surface 一律 reload で常に正しい。上書きの編集は設定パレットのスコープトグル（[settings](../palette/settings.md)）。上書きの無い workspace は global で動く。
