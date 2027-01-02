---
title: 設定
description: キュレート既定・ユーザー設定・gui.conf の 3 層後勝ち構成と外観・透過・実効設定の反映契約
updated: 2027-01-02
---

# 設定

Orbe の既定を効かせつつ `~/.config/ghostty` を尊重し、GUI 変更を最優先にする 3 層後勝ち構成と反映契約を定める。

## 3 層読み込みと gui.conf

`Config.load()` が 1) キュレート既定 `app/orbe-defaults.conf`（同梱時のみ）→ 2) ユーザー設定 `~/.config/ghostty`（不変更・テスト差し替え seam）→ 3) GUI 管理層 `StateDir.base()/gui.conf`（存在時のみ）の順で後勝ち読み込みする。

- **テーマ固定**: `light:OrbeLight,dark:OrbeDark` のみ同梱し `DesignSystem/OrbePalette.swift` から生成する（WCAG AA・SSOT・実在をテスト検証）。`gui.conf` は設定値によらず `theme` 行を常時出力しユーザー層の `theme =` を無効化する。
- **フォントと CJK/記号**: `font-family` はプライマリ等幅 1 本（JetBrainsMono Nerd Font）に絞り、補助フォント（非カラー版）はプロセス登録で discovery 候補に留める。日本語とシンボル制約内の囲み英数字・記号は `Hiragino Sans W3` へ固定し VS16 絵文字点は切り欠く。
- **gui.conf 書出**: [settings](../palette/settings.md) は明示値のみ sparse 出力するが、絵文字 `font-codepoint-map` は常時分岐する（Noto は同梱 map、Apple は非出力）。`font-family` は空値リセット後に 1 本再指定する。
- **安全・操作既定**: `shell-integration-features = no-cursor,no-title,no-path`（[chrome](../chrome/chrome.md) 競合と `orbe`→`Orbe` 誤解決防止 → [cli](../control/cli.md)）、`macos-option-as-alt = true`（[api](../control/api.md) 非依存）、`clipboard-read = deny`（[terminal/core](../terminal/core.md)）、選択コピー・中クリック貼付を既定とする。
- **見ているだけの画面の上書き**: 見ているだけの画面（[host](../terminal/host.md)）だけに、3 層の結果へ同梱の `app/orbe-view-only.conf` を重ね、プログラムによるクリップボードへの書き込みを止める。同じ出力をすべての画面が処理するので、止めないと、見ているだけの画面がある Mac のクリップボードまで書き換わるため。操作中になると 3 層の結果へ戻す。重ねるときに利用者の設定ファイルは読み直さない（未反映の編集が、その画面だけに効くため）。

## 実効設定・反映・外観透過

- **スコープと直読み**: global にアクティブ [workspace](workspace.md) 上書きを重ねる。`harness-fallback-threshold` / `overage` のみ全体専用（[harness](../agent/harness.md)）。非端末設定とジョブ既定 3 キー（[jobs](jobs.md)）は `gui.conf` 非経由で対象 workspace 実効値を直読みする。
- **反映集約**: `WindowController.applyActiveWorkspaceConfig()`（外観同期→`gui.conf` 再生成→reload）へ一本化し、全 surface 一律 reload と [host](../terminal/host.md) 配信を行う。
- **外観と透過**: `NSApp.appearance` 変化時は全 surface へ先行通知して mode 2031 逆転を防ぐ。透過と CGS ブラー（フルスクリーン除外）は host が NSWindow へ対で適用し、`ChromeTranslucency` で chrome（[layout](../chrome/layout.md)）を同期する。
