---
title: chrome とメニューバー
description: 常駐 2 段 StatusRow・連とセグメントの並び不変条件・状態表示・常駐メニューバー投影の契約
updated: 2027-01-01
---

# chrome とメニューバー

ターミナル外側に常駐する 2 段 `StatusRow` と、非前面時に要対応エージェント・ジョブ通知を伝える常駐 `NSStatusItem`（メニューバー投影）の契約。

## ウィンドウ状態と上段（TopBar）

- **枠と透過**: タイトルバーを隠し信号機ボタンを上段へ収める（フルスクリーン等で不在時は左余白を畳む）。透過時は `StatusRow` 全体に端末面と同濃度の veil を敷く（[layout](layout.md)・[config](../platform/config.md)）。
- **非 main・最前面固定**: 窓が main でない間（信号機と同基準）は glow を消し全体を退いた見た目にするが、状態グリフは色を保つ（[design-system](../../design/design-system.md)）。`⌘⇧P` 固定中は上段へアイコンを足さず外周縁と外側の光だけで示し、本文へにじませずフルスクリーン中は消す。
- **TopBar**: 左から信号機余白・workspace 名（`ORBE_STATE_DIR` 設定時のみ右隣に build-id〔短縮 SHA、debug は `-debug`、未コミット変更時は `+` 付与〕を dim 表示）・現在地、中央ドラッグ面、右端に横断件数ストリップと設定歯車（[settings](../palette/settings.md)）を置く。
- **現在地と件数**: 現在地はタブ面で実効 cwd、エディター面で Files / Changes / `PR #N`（[pull-request](../editor/pull-request.md)）、Home では非表示。ストリップは全 WS の activated タブ（休眠・[ジョブ会話](../agent/harness.md)除外）と[ジョブ確認待ち](../platform/jobs.md)（1 件=`waiting` 1 件）を集計し Attention 入口を兼ねる（[palette/workspace](../palette/workspace.md)）。

## 下段（タブ行）と連・セグメント

- **連とセグメント**: 同一 workspace・同一 git worktree ルート（管理外は cwd 自身）の集合を**連**（エディター共有単位）、隣接塊を**セグメント**と呼ぶ。1 連は通常と[ジョブ](../platform/jobs.md)の最大 2 セグメントに分かれ、2 枚以上のみ識別色で囲み、状態色で背景を塗らない。Home のみ左端に横スクロール外の固定セルを置く（[layout](layout.md)）。
- **配列不変条件**: 配列順＝画面順とし、「同セグメント隣接」「ジョブのタブ（ジョブ会話・ジョブ経由端末）を右端分離」を常に保つ。追加・`cd` 移動・並び替えもこれを維持する。ジョブ会話のタブは確認待ち時に裏で開き、実行終了時に残す理由が無ければ閉じる（いずれも右端で行い、表示面・選択タブ・入力焦点を変えない → [harness](../agent/harness.md)）。
- **操作と overflow**: 連内「＋」（同 worktree 追加＋閉じた会話の再開。0 タブ・ジョブ選択時は非表示）と `worktree` ボタンを持つ。幅不足時は行全体で比例縮小し、全セル下限時のみ水平スクロールする。中クリックで即閉鎖、端末タブ右クリックで状態リセットを行う。

## タイトル・状態・更新駆動

- **タイトル優先順**: ① 明示（`⌘R` インライン改名・sticky）→ ② 会話名（端末タブはローカル記録の非永続解決 → [notify](../agent/notify.md)、ハーネスは会話タイトル → [harness](../agent/harness.md)）→ ③ アプリ報告（端末 OSC 0/2、cwd 同値除外 → [terminal/host](../terminal/host.md)）→ ④ `rootPath` 基準の短縮 cwd。
- **状態グリフ**は activated タブにのみ表示する。前面キー窓のタブ面に出ているタブ（エディター除外、⌥ 透かし含む）で、完了後にキー（修飾キーのみを含む）・クリック・スクロールの操作があれば `done` を既読にする。通常は既読後に `idle` に戻る。[ハーネスの初回送信時の接続失敗](../agent/notify.md)は未接続のため、既読後に状態を消し、`idle` の件数にも含めない。操作を条件にするのは、離席直後の完了を既読にせず、[iPhone へ通知](../control/push.md)するため。画面閉鎖中はすべての完了を未読のまま通知する（[layout](layout.md)）。端末タブのみセッション ID を保ったまま手動でリセットできる。
- **非可視時の表示停止**: 本体が App Nap を常時抑止するため（[architecture](../../architecture.md)）、状態アニメーション・進行表示・経過時間など時刻依存表示は所属ウィンドウ非可視・画面閉鎖・非表示面の間は更新を止め（`VisibleTimelineView`）、再表示時は現在時刻から再開する（低頻度・短時間の tips・相対時刻・メニューバーピル演出のみ継続）。
- **更新とトースト**: イベント駆動とし `StatusRow` snapshot は tick 末尾へ coalesce する。アップデート再起動待ちトーストは非モーダルで右下へ一度だけ重ねる（[update](../platform/update.md)）。

## メニューバー投影

常駐 `NSStatusItem` 1 個で `AttentionStore` を [palette/workspace](../palette/workspace.md) と共有する。画面閉鎖中も同一に動き、ドロップダウン表示のみでは画面を開かず前面化操作で開く。

- **起動条件と 4 態**: 無人モード（`LSBackgroundOnly`）では作成せず背面 `⌘⌘` も監視しない。システム外観へ追従し、①静か（要対応 0、`working` のみ含む）／②滲み出しピル／③件数ピル（`waiting`+`done` タブとジョブ確認待ちの合算）／④ドロップダウンを単一ピルの変形として幅飛びを防ぐ。
- **滲み出しピル**: タブの `waiting`/`done` 実変化（見ているタブ除外）と[ジョブの知らせ](../platform/jobs.md)を 1 度だけ組み、[通知音](../agent/notify.md)と共用する。不透明暗地・到来時 WS 設定滞留とし、幅予算を開閉進捗や現在件数に依存させない。クリックで前面化して遷移する（保護オーバーレイ中は前面化のみ）。
- **ドロップダウン**: クリックまたは背面 `⌘⌘` で非前面表示し、activated タブ（休眠・`idle`・未報告・ジョブ会話除外、`waiting`/`done` 降順＋`working` 1 行集約）とジョブ確認待ち（`notify` 設定によらず解けるまで掲載。失敗・完了・きっかけ問題は非掲載）を投影する。行クリックで対象タブ／ジョブ会話へ遷移し、最下段に区切り線を挟んで「すべて終了」（[terminal/core](../terminal/core.md)）を置く。
- **更新駆動**: ウィンドウ再描画に依らず `SessionChange`（[layout](layout.md)）とジョブ確認待ち変化（始まり・問い合わせ変化・終わり）から coalesce 更新し、画面閉鎖中も最新を保つ。
