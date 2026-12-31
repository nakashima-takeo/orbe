---
title: ビルドチャネル
description: dev / release の 2 チャネル。ORBE_CHANNEL を唯一の入力に identity を全導出し、dev は「Orbe Dev」として本番と併存する
updated: 2026-12-31
---

# ビルドチャネル

開発ビルドと公開ビルドを別 identity のアプリとして共存させる仕組み。チャネルは dev / release の 2 つで、`scripts/build-app.sh` の env `ORBE_CHANNEL` が唯一の入力。厳密一致の `release`（`release-app.sh` だけが立てる）のみ release、それ以外はすべて dev になる。

| | dev | release |
|---|---|---|
| bundle ID | `dev.orbe.app.dev` | `dev.orbe.app` |
| 表示名（CFBundleName / CFBundleDisplayName） | Orbe Dev | Orbe |
| [端末ホスト](../terminal/host-process.md)の bundle ID | `dev.orbe.app.dev.terminal-host` | `dev.orbe.app.terminal-host` |
| 端末ホストの表示名 | Orbe Dev Terminal Host | Orbe Terminal Host |
| アイコン | アンバー地（glyph は共有） | オリジナル |
| エージェントプラグイン名（＝MCP サーバー名） | `orbe-agent-dev` | `orbe-agent` |
| [Home](workspace.md#home) のフォルダ | `~/orbe-dev/` | `~/orbe/` |
| Swift 定義 | なし | `-DORBE_RELEASE` |
| インストール先 | `/Applications/Orbe Dev.app`（local-release） | `/Applications/Orbe.app`（DMG / Sparkle） |

## 導出の規律

- **`app/Info.plist` は 1 枚が SSOT。** dev の identity 差分はビルド時に導出して上書きする（release は無加工）。アイコンも `app/Orbe.icon` 1 つが SSOT で、dev は背景 fill だけ差し替えて actool にかける。エージェントプラグインも同じ形で、`app/agent-plugin/` が release の名前を持つ SSOT・dev だけビルド時に名前を焼き直す（焼き漏れはビルドを落とす。名前が 1 つでも残ると dev が release の枠を奪う——[agent/plugin-package](../agent/plugin-package.md)）。`CFBundleExecutable` は両チャネル `Orbe`。端末ホストの bundle ID・表示名・版は、上書きが済んだ Orbe の Info.plist から導く。元の `app/terminal-host/Info.plist` は、どれも持たない。
- **Swift 定義は `-DORBE_RELEASE` の 1 本**（release がオプトイン）。素の `swift build` は dev になる——フラグを付け忘れた経路が本番 identity へ落ちないための極性。コードがこの定義を読むのは 1 か所（`OrbePaths.channel`）だけで、チャネル identity・更新確認の起動ゲート・Home のフォルダ名はその値から導く。
- **ビルド構成（debug / release）は、チャネルから独立した入力**で、`scripts/build-app.sh` の引数 `-c` で決める。チャネルは「どのアプリとして作るか」、構成は「最適化するか」を決める。動作確認用の `.app` は、確かめるまでの待ち時間を短くするため debug（既定）にする。常用の開発版（dev チャネル）と公開版（release チャネル）、速さを計測する `.app` は release にする。
- **チャネル identity（`OrbePaths.channelBundleId`）はビルド時のチャネルから導く。** 値は表の bundle ID と一致する。[隔離起動](#隔離起動)でプロセスの bundle ID が異なる場合も、タブの環境変数と[プラグイン](../agent/plugin-package.md)にはチャネル identity を使う。隔離インスタンスのエージェントは、同じチャネルの常用の Orbe が登録したプラグインを使用する。
- **バンドルを持たない実行体（`orb`・`orbe-mcp`・`orbe-request`）は `Bundle.main.bundleIdentifier` が取れない**ため、state の置き場もチャネル identity から解決する。同一チャネルでビルドされた GUI と CLI は必ず同じ state / control.sock を解決する。
- **state は bundle ID 由来で全分離**（[persistence](persistence.md)）。dev と release は workspaces・settings・control.sock・登録したハーネスのプラグイン・UserDefaults を共有せず、端末ホストも別々に動くので、同時起動できる。Home のフォルダもチャネルごとに別の名前で、共有しない。
- dev は Sparkle の更新確認に行かない（[update](update.md) の起動ゲート）。
- [ログイン項目](login-item.md)への最初の登録は、release だけが自動で行う。dev は、設定で有効にしたときだけ登録する。登録は bundle ID ごとに分かれる。

## 隔離起動

`sandbox-run.sh start` は指定したアプリのコピーを「Orbe Sandbox」として起動する。コピーの `Info.plist` に `ORBE_STATE_DIR` を設定し、手動で再起動した場合も常用の state・Home・各 CLI へのプラグイン登録から隔離する。

OS の設定項目が起動ごとに増えないよう、隔離インスタンスは bundle ID `dev.orbe.app.sandbox` と UserDefaults を共有する。dev・release とは別の設定を使う。コピーの中の[端末ホスト](../terminal/host-process.md)も、bundle ID を `dev.orbe.app.sandbox.terminal-host`、表示名を「Orbe Sandbox Terminal Host」に差し替える。フォルダへのアクセス許可は OS がコピーの ad-hoc 署名とも照合する。`Info.plist` が持つ state ディレクトリごとに `Orbe.app` 側の署名が変わるため、同じビルドでも次の隔離起動で許可を求められる場合がある。

隔離インスタンスは、[ログイン項目](login-item.md#登録できる-orbe)に触れない。設定に「ログイン時に起動」の行も出ない。

ハーネスの[アダプタの自動導入](../agent/harness.md#世代別不変配置ライフサイクル通信隔離)と[プラグインの自動更新](../agent/harness.md#プラグインの登録取得更新)は、隔離インスタンスでは行わない。人が始めた導入・登録・更新は、隔離先の state に対して行う。

- **承認モード（既定）**ではウィンドウを前面に表示する。
- **無人モード（`--unattended`）**の対象は、`LSBackgroundOnly` によるバックグラウンド起動に対応した Orbe ビルドに限る。ランチャーはコピーの `Info.plist` に `LSBackgroundOnly = true` を設定し、`open -n -g` で起動する。Orbe はアクティベーションポリシーを `.prohibited` に保つ。ウィンドウは非表示で、入力フォーカスは移動しない。[端末を開き直したことを知らせるシート](../terminal/core.md#端末ホストが終わったとき)も表示しない。Dock・⌘Tab・[メニューバー](../chrome/menubar.md)に項目を表示せず、⌘⌘ のグローバル監視や[通知音・警告音](../agent/sound.md)の出力も行わない。

起動モードはコピーの `Info.plist` が持つ。終了後の開き直し（`reopen`）では同じコピーを起動し、新しい版への入れ替え（`swap`）では稼働中のコピーのモードを新しいコピーに引き継ぐ。[端末ホスト](../terminal/host-process.md#アプリとしての形)は両モードとも画面を持たず、前面のウィンドウと入力先を変えない。

[制御 API](../control/api.md) とジョブは両モードで利用できる。AppKit から通常の終了要求を受けると、通常起動と承認モードでは必要に応じて[終了確認](../agent/harness.md#中断終了再起動復元)を行う。無人モードでは確認を省き、[実行中のジョブの停止](jobs.md#orbe-を終了したとき)と[端末の停止](../terminal/core.md#アプリの終了)を含む終了処理に進む。入れ替えの際の[更新のための終了](update.md#更新のための終了)も確認を待たずに確定し、端末を残す。

強制終了後も macOS の保存状態を無視して [Orbe 独自の復元](persistence.md#復元の挙動)を行うため、ランチャーは両モードの起動・開き直し・入れ替えで起動引数 `-ApplePersistenceIgnoreState YES` を指定する。この引数はアプリとグローバルのユーザー設定に優先する。管理者の強制設定は起動引数に優先する。
