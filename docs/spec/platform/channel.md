---
title: ビルドチャネル
description: dev / release の 2 チャネル。ORBE_CHANNEL を唯一の入力に identity を全導出し、dev は「Orbe Dev」として本番と併存する
updated: 2026-12-28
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
- **チャネル identity（`OrbePaths.channelBundleId`）はビルド時のチャネルから導き、プロセスの bundle ID からは読まない。** 値は表の bundle ID と同じだが、プロセスの bundle ID と一致するとは限らない——隔離起動（`sandbox-run`）は、チャネルを変えずに bundle ID だけを `dev.orbe.app.sandbox` に差し替えたコピーを起動する。タブへ注入する identity とプラグインの刻印（[agent/plugin-package](../agent/plugin-package.md)）はチャネル identity なので、隔離インスタンスのタブの agent は、同じチャネルの常用の Orbe が登録したプラグインで動く。
- **バンドルを持たない実行体（`orb`・`orbe-mcp`）は `Bundle.main.bundleIdentifier` が取れない**ため、state の置き場もチャネル identity から解決する。同一チャネルでビルドされた GUI と CLI は必ず同じ state / control.sock を解決する。
- **state は bundle ID 由来で全分離**（[persistence](persistence.md)）。dev と release は workspaces・settings・control.sock・UserDefaults を共有せず、端末ホストも別々に動くので、同時起動できる。Home のフォルダもチャネルごとに別の名前で、共有しない。
- dev は Sparkle の更新確認に行かない（[update](update.md) の起動ゲート）。
- **OS が bundle ID で分ける設定は、dev・release・隔離起動で別々。** フォルダなどへのアクセスの許可・UserDefaults がこれに当たる。隔離起動は「Orbe Sandbox」の名前で動くので、検証が常用の Orbe の設定に触れない。コピーの中の端末ホストも、bundle ID を `dev.orbe.app.sandbox.terminal-host`、表示名を「Orbe Sandbox Terminal Host」に差し替える。state の隔離（`ORBE_STATE_DIR`）もコピーの Info.plist が持つので、終了して開き直しても、常用の state・Home・各 CLI へのプラグイン登録に触れない。隔離インスタンスどうしは UserDefaults を共有する。フォルダなどへのアクセスの許可は、OS がコピーの ad-hoc 署名とも照合し、その署名は Info.plist が持つ state の置き場によって隔離起動のたびに変わるので、同じビルドでも次の隔離起動には引き継がれない。起動ごとに別の bundle ID にしないのは、OS の設定画面と設定ファイルに使い捨ての項目が増え続けるため。
