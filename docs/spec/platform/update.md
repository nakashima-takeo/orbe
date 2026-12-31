---
title: アプリ内アップデート
description: Sparkle 2 の自前 3 面 UI・更新終了時の前版タブ互換契約・配信鍵と起動ゲートの規則
updated: 2026-12-31
---

# アプリ内アップデート

Sparkle 2（`Sparkle.framework` 同梱）でサイレント確認・自動 DL・検証（EdDSA＋コード署名）を行い、自前ユーザードライバの状態モデルを唯一の正本として 3 面（トースト・変更内容シート・[settings](../palette/settings.md)）へ投影する。

## UI・設定・配信ゲート

- **通知とシート**: 再起動待ちでバージョン 1 回だけ非モーダルトーストを出し明示操作まで消さない（適用待ち中は次版を確認せず次起動後に確認）。変更内容シートは `cmark-gfm` 描画で画像は非通信平文、リンクは `http` / `https` / `mailto` のみ許可。「更新を確認…」は画面閉鎖中なら先に画面を開き、「今すぐ再起動」要求はセッション境界を越えない。
- **トグル（既定全オン）**: 自動確認・自動 DL（Sparkle 直結、初回許可プロンプト抑止）と「すべて終了」で適用（`⌘Q`・`✕` の画面閉鎖では非適用。オフ時は自動 staging を止め明示再起動のみ適用）。
- **配信と鍵**: appcast は `https://github.com/nakashima-takeo/orbe/releases/latest/download/appcast.xml` 固定とし、DMG と EdDSA 署名付き `appcast.xml` を同時公開する（秘密鍵非同梱、整数 `CFBundleVersion` 比較）。
- **起動ゲート**: release 常時有効、dev（`-DORBE_RELEASE` 未定義）は `SUFeedURL` 上書き時のみ、テスト・隔離起動（[build](../../guides/build.md)）は不活性。

## 更新終了と前版タブ互換

- **終了境界**: 「今すぐ再起動」と [`quit_for_update`](../control/api.md) はシェルを止めず本体のみ終了し新版が再接続する（[core](../terminal/core.md)）。更新終了は同梱 `Updater.app` 要求と `quit_for_update` のみとし、「すべて終了」等は通常終了とする。更新後の再起動は画面を表示して開始し、ログイン項目の登録・解除は更新で行わない。
- **公開後の不変契約**: 前版タブに残る以下は不変とする（新版追加の環境変数は不在でも動作）。
  - `Contents/Resources/` 配下 `bin/`・`zsh`・`terminfo`・`ghostty`
  - `control.sock` / `report.sock` と `ORBE_SOCK` / `ORBE_TAB` / `ORBE_SHELL_ID` / `ORBE_BUNDLE_ID` / `ORBE_USER_ZDOTDIR`
  - [プラグイン](../agent/plugin-package.md)名・シム（`hooks/orbe-agent-status.sh`・`hooks/orbe-agent-request.sh`・`mcp/orbe-mcp.sh`）・state 配置・CLI 引数
  - [制御 API](../control/api.md) 形式・ソケット配置（同一 state 内実体でリンク不可）・所有 PID 記録（拡張属性 `dev.orbe.control.pid` 32-bit LE 整数）、端末ホストの[報告・預け値形式](../terminal/host.md)（[persistence](persistence.md)）
