---
title: ターミナル基盤
description: libghostty の surface を NSView に埋め込む土台、端末ライフサイクル、IME、スクロールバック検索、入力の契約
updated: 2026-12-31
---

# ターミナル基盤

[libghostty](libghostty.md) の surface を NSView へ埋め込んで Metal 描画し、シェル実行を [端末ホスト](host.md) へ分離する基盤。正本は `Sources/Orbe/Core/Terminal/`（`TabTerminal`・`TabTerminals`・`SurfaceView`・`GhosttySurface`）と `Sources/Orbe/Features/Search/`。

## 起動時の前処理

- **`SIGPIPE` 無視**: `ghostty_init` 前に無視し、ソケット切断後の write による本体終了を防ぐ。
- **親セッション隔離**: Claude Code セッション内から起動しても各タブが独立セッションになるよう、判定用環境変数を明示列挙で除去する（設定・認証系は保持）。

## 端末と画面の分離

- **責務分離**: シェル 1 つを表す `TabTerminal`（起動・再接続・預け値更新・貼り付け・キー入力・待たせた入力の破棄・読み取り・面接続・立て直し・終了）と画面部品 `SurfaceView`（打鍵・マウス・IME）の寿命を分離する。起動・制御 API 入出力・終了確認は画面部品なしで働く。
- **main 固定と所有**: `TabTerminal` の操作・通知と surface の生成・操作・破棄はすべて main 固定、文字読み取りは非同期完了。surface は `TabTerminal` 所有・`SurfaceView` 借用とし、逆参照は弱参照で循環を防ぐ。
- **遅延生成と寸法**: `SurfaceView` は初回表示時に生成し、ホスト終了時とタブ番号付け直し時（[persistence](../platform/persistence.md)）に作り直す（初期寸法未確定時のみ最初の 1 枚を先行生成）。起動寸法は画面可視有無に依らずウィンドウ内確定寸法を用い、不正サイズ（負・0 面積・非有限）は渡さない。
- **入力待機と未表示境界**: 起動応答・画面復元完了まで打鍵・貼り付け・キー割当を順序待機し（貼り付けは押下時の中身を保持）、到達不能状態では破棄する。未表示タブではベル・OSC 52/5522・mode 1004 は発生せず、エージェント通知のみ端末ホスト経由で動く（[notify](../agent/notify.md)）。
- **異常復元**: 使用不能時は状態表示を重ねる。ホスト終了時はタブ属性・会話 ID・会話名を保ち休眠を経て再開し（[workspace](../platform/workspace.md)）、開き直し通知シートは画面閉鎖中・Dock 格納中なら再表示時まで保留する（無人モード・強制終了時は出さない）。短時間反復異常時は自動再開を止め、応答なしの強制終了は利用者操作のみとする。

## 描画・可視性・フォーカス

- **layer-hosting**: libghostty が自前レイヤを代入してから `wantsLayer` を立てるため、host 側で先に立てない。
- **可視性同期**: `window != nil && 器が描く指定 && ウィンドウ可視` を surface と端末ホストへ同期する。エディター被覆中もアクティブ端末の描画を継続し、不可視中は描画のみ止めて PTY を前進させる。
- **フォーカスと寸法**: フォーカスは「first responder かつ key window」。単一窓共有のため端末発のウィンドウリサイズ（CSI 8 t）は無視する（[shell](../editor/shell.md)）。`Cmd+↑`/`Cmd+↓` は chrome が先取りする。

## 入力・IME・クリップボード

- **クリップボード（安全境界）**: 既定 `clipboard-read = deny`（[config](../platform/config.md)）で端末発読み取りを拒否し、確認 UI なしでユーザー発ペーストのみ許可する（mode 5522 paste event 非対応を受け入れる）。書き込みは宛先不問で一般クリップボードへ UTF-8 plain text のみ置く。
- **マウス・キー**: 選択即コピー・中クリック貼り付けを既定とし、前面ビュー上のマウス・スクロールは透過させない。C0・DEL・PUA 関数キーは `key.text` なしで keycode のみ送る（修飾欠落防止）。リンクは [links](links.md)。
- **日本語 IME（`SurfaceView+IME.swift`）**: `NSTextInputClient` 準拠で chrome キー・補完を先取り後に IME へ渡す（変換中 ⌘ キーは窓の根で IME 優先 → [layout](../chrome/layout.md)）。確定文字はキー経路で送りブラケットペーストにしない。`composing` は IME 解釈前後の OR として Backspace 貫通を防ぎ、preedit 開始で補完ポップアップを閉じる（[completion](../palette/completion.md)）。
- **ドロップ・参照入力・Edit**: ドロップとエディター参照入力は制御文字を除いたシェルエスケープで Enter なし挿入する（参照入力はペースト経路）。`SurfaceView` は `copy:`/`paste:`/`selectAll:` を実装せず Edit メニューの key equivalent 消費を防ぐ。

## スクロールバック検索（`⌘F`）

- 検索本体は [libghostty](libghostty.md) へ委譲し、`SEARCH_TOTAL` / `SEARCH_SELECTED` を件数正本とする（検索中断時の総数 0 は未確定扱いとして伏せる。探索完了未通知の境界を受け入れる）。
- 状態モデルと件数規則はファイル内検索（[code](../editor/code.md)）・会話内検索（[harness-stream](../agent/harness-stream.md)）と共有する。次候補は `.onSubmit`（IME 確定 Enter 非発火）、入力・スクロールを透過させず連移動時は入力とキャレットを保持する。

## ライフサイクルとビルド

- **画面閉鎖と単一終了関門**: `⌘Q`（「画面を閉じる」）と `✕` はアプリを終了せず画面のみ閉じる（画面開閉・`--background`・ログイン起動は [layout](../chrome/layout.md)）。アプリ終了（アプリ／メニューバーの「すべて終了」・Dock「終了」・更新再起動・ログアウト/システム終了。窓全閉では終了しない）の確認は 1 か所・1 回に集約し（無人モードは省略）、確認表示時は閉じた画面を先に開く（確認中の `⌘Q` は画面のみ閉じ確認を維持、取消時は画面を保つ）。
- **通常終了と更新終了**: 通常終了は実行中プロセスを確認してホストごと停止し、確定後は受け取りを止めてタブ閉鎖連鎖を防ぐ。[更新のための終了](../platform/update.md)はシェルを止めず離脱し実行中プロセス確認を出さない（[harness](../agent/harness.md)・[persistence](../platform/persistence.md)）。
- **タブ閉鎖**: 閉鎖要求は次 run loop で処理する。起動直後終了・`wait-after-command` 時は画面残留しつつ会話終了扱いとし、寿命ログ `closed` 記録後に会話名を消去して `agent_state` の `clear` を出す（[notify](../agent/notify.md)・[persistence](../platform/persistence.md)・[api](../control/api.md)）。閉鎖時は画面離脱後に端末終了し `ESC[O]` を届ける。
- **ビルドと権限**: 本体（`Orbe` / `orbe-app`）は `GhosttyKit` のみリンクする（[libghostty](libghostty.md)）。端末テーマは識別色 SSOT 生成で WCAG AA 4.5・drift を検証する。TCC マイク許可は Orbe 判定のため宣言とエンタイトルメントを Orbe に置く（[host](host.md)）。
