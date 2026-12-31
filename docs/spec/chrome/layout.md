---
title: レイアウト・画面開閉・Home
description: SwiftUI ホスト構成・SessionController/WindowController 分担・照合・画面開閉とログイン起動・オーバーレイ保護・Home 固定タブ
updated: 2026-12-31
---

# レイアウト・画面開閉・Home

1 ウィンドウのビュー階層・状態所有・入力・フォーカス・画面開閉とログイン起動・オーバーレイ・[Home](../platform/workspace.md) 専用画面の土台。正本は `AppShell`・`WindowController`・`SessionController`・`AttentionController`・`SessionStore`・`ScreenState`・`GroupFaces`。

## ホスト構成と状態所有

- **階層と面の器**: `AppShell`（`ChromeHostingView`）配下に `BackgroundGlow`・上段 chrome・下段 content（AppKit passthrough）。content は連ごとの器（Z=0 タブ面／Z=1 エディター → [editor/shell](../editor/shell.md)）でエディター表示中は下を隠し二重 veil 防止。
- **環境とオーバーレイ**: main 状態・信号機・`ChromeTranslucency` は `WindowController` が単一注入。パレット・オンボーディング・ハーネスポップオーバー・[タブ追加](chrome.md)は `AppShell` 単一オーバーレイへ載せ背後操作を遮断。
- **ドメインと画面の分離**: 純粋型 `SessionStore`・`ScreenState`（前面 WS・各 WS 選択・エディター表示・窓寸法）を `SessionController` が所有し、タブ/WS 操作・起床・連管理・採番・永続・端末照合・設定適用を画面非依存で担う（[workspace](../platform/workspace.md)）。`WindowController` は窓・chrome・画面部品（タブ面・`GroupFaces`）を束ね `SessionChange` を即時投影。
- **通知制御の分離**: `SessionController` 配下の `AttentionController` が `SessionChange` から見ているタブ判定・`done` 消費・通知音・ピル・未読一覧を担う。`WindowController` は窓キー・全画面・⌥ 透かし中タブと、ウィンドウが操作を受け取ったことを伝え、画面無しでも通知・未読が機能する。

## 照合・起床・通知

- **単一照合と描画**: 状態更新と起床は `SessionController` 命令（選ぶ／エディター表示／`⌘E`）、画面反映は単一描画関数＋`reconcileContent()` を 1 回のみ呼ぶ（別 WS 遷移も全更新後 1 回）。⌥ 透かしは焦点保持のため描画関数を通さず器へ反映し `AttentionController` へ通知。
- **起床規律**: 前面選択は即時、隠れ端末は後続 tick で順次起床、復元休眠ハーネスは選択時に会話 DB 再結合、背景・非選択新規は非前面で即時起床（ハーネスは初回入力時のみ接続開始）。
- **一方向通知**: 上位通知は `TabEvent` へ集約し `SessionController` が制御 API 出力を先行させる（`seq` 順序維持 → [control/api](../control/api.md)）。タイトルは表示名解決後の変化時のみ通知し、同一性変化時は預け込み前に寿命遷移と[会話名](../agent/notify.md)消去を行う。
- **`SessionChange` と事前同期**: `SessionChange` は変更後通知が原則（制御 API の [watch_state](../control/state.md) も購読）で、面生成・連統合引継ぎ・会話閉鎖/終了/Home 固定交代/ジョブ会話自動閉鎖判定時の変換中文字・Stash・未保存文書確認のみ事前同期する。

## 画面開閉とログイン起動

- **画面閉鎖と復帰**: `⌘Q`（「画面を閉じる」）と `✕` は確認なしで macOS「アプリを隠す」として画面のみ閉じ、窓・タブ・未保存文書を保持し全機能を稼働継続。復帰は Dock・Finder・Spotlight・`⌘Tab`・メニューバー・2 つ目の起動（前面化のみ不可）。閉鎖中も制御 API は非表示で反映し、`--background` は既起動時非前面化終了・新規時即閉鎖開始。
- **ログイン項目登録**: `SMAppService.mainApp` で `Orbe.app` のみ登録（端末ホスト非登録）。正本は macOS のみで複製なし（設定／システム設定切替、成否は操作後状態、メイン外直列実行）、`release` のみ初回起動時に 1 回自動登録（済／手動切替済を `UserDefaults` 記録、`dev` は手動）。
- **登録対象と重複防止**: 登録・読取は `/Applications`・`~/Applications` 配下の `.app` に限定し、`build/`・DMG・隔離時は読取自体を行わず bundle ID 乗っ取りを防ぐ。オン中は macOS 再ログイン自動復元から外し重複起動を防止。
- **起動判定と初期隠蔽**: 初回イベント印で「ログイン項目 → 閉鎖」「再ログイン開き直し → オン閉鎖・オフ表示」「他 → 表示」を決定。判定材料（初回イベント、開き直し時は初回登録試行後の状態）が揃うまで出さず待ち復元は進行（待機・隠蔽前に人が開けば上書きしない）。
- **隠蔽条件と復元**: 閉鎖開始時は Dock 上の他アプリ（`loginwindow` 除外）へ前面を渡せる時点で隠し、強制前面戻しと `⌘Tab` 誤認を防ぐ。state 専有前の二重起動は既存を開き、ログイン起動時もアクティブ WS の端末復元・会話再開は通常起動と同一。

## オーバーレイ保護・最前面固定・ヘルプ

- **排他と保護**: 前面オーバーレイは常に 1 つで離脱時に即時解放。言語選択・オンボーディング・更新内容・clone 中の [WS 作成](../palette/workspace.md)・処理中/確定保留中の [worktree パレット](../palette/worktree.md)は外部操作で閉じない。
- **最前面固定（`⌘⇧P`）**: 非永続の窓状態として通常窓属性のまま前面固定。フルスクリーン中は通常レベルへ戻し無効化、外側の光は背面クリック透過子窓で描く。
- **ヘルプ（`⌘H`）**: アプリメニューに項目を持たず chrome キーでトグル開閉。表示中は `⌘H`/`Esc` 以外の `⌘` 併用（`⌘Q` 含む）と修飾単独を抑止し試し押し専用にする（静的網羅をテスト保証）。

## キー分類・フォーカス・基点

- **IME と網羅分類**: 変換中入力は転送口・入力欄で chrome キーより優先、修飾単独（`⌘⌘`・⌥ 長押し）は非消費観測。chrome キーは default なし網羅分類で振り分け、前面ハーネス焦点時はハーネスへ単一降下（[harness-stream](../agent/harness-stream.md)）。
- **排他フォーカス**: 描画・オーバーレイ閉鎖・改名確定・制御 API 表示変更で表示面へ復帰しオーバーレイ中は背面へ逃がさない（ハーネス焦点・露出は窓側単一同期）。
- **基点・復元・外部エディタ**: cwd 基点は選択タブ実効 cwd（Home 専用フォルダ、0 タブは `rootPath`）。`⌘⇧T` は閉じた端末・ハーネス会話を統合復元（[persistence](../platform/persistence.md)・[palette/workspace](../palette/workspace.md)）、`⌘⇧E` は `$VISUAL` → GUI `$EDITOR` → 子プロセス PATH 既知エディタ順で開く。

## Home の固定タブと昇格

- **固定タブの境界**: タブ行左端の横スクロール外固定セル（選択・先頭巡回のみ、閉鎖・移動・改名なし）。実体は Home 専用フォルダの[0 ターン目ドラフト](../agent/harness-stream.md)で、タブ配列・`workspaces.json`・件数・[制御 API](../control/api.md)一覧から除外しつつ、エディター・設定・焦点・終了取消・[worktree 掃除](../palette/worktree.md)使用中判定に含める。Stash・書きかけは会話 DB 専用領域へ永続化。
- **昇格と tips**: 初回接続開始で通常タブへ昇格し空ドラフト補充（失敗・取消でも戻さず、送信外 Stash を引継ぎ `workspaces.json` 保存後に会話 DB へ永続化。開始不能時は残留）。表示・前面復帰時は描画後遅延で診断を再評価し空入力・非失敗時のみ CLI・モデルを選び直す。tips は操作・レア tip を共通非重複順で出しホバー・入力中・非表示・Reduce Motion 時は停止。
- **送信時の表示位置**: 入力欄に収まらない文は、送信時に見えていた先頭の文字を含む行から表示する。折り返しが変わっても、その行が入力欄の上端で隠れていた高さを保って上がり始め、上下の行が順に現れる。
