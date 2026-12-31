---
title: エージェントプラグイン（配布物）
description: claude・codex・agy へ状態追跡 hook と MCP サーバーを届ける配布パッケージの契約
updated: 2026-12-31
---

# エージェントプラグイン（配布物）

`app/agent-plugin/` は `claude` / `codex` / `agy` へ状態追跡 hook（[notify](notify.md)）と Orbe MCP サーバー（[api](../control/api.md)）を、`claude` にはさらに[確認に答える hook](claude-requests.md)を届ける純テキストパッケージ。シムが `.app` 同梱の `orbe-report` / `orbe-mcp` / `orbe-request` を環境変数越しに `exec` し、本体と版を揃える。

## 構造・チャネル分離・導入契約

- **2 ディレクトリ分離**: `claude`/`agy` 用の `plugins/<名>/` と `codex` 専用の `codex/<名>/`（シムと空サーバーをビルド時実体コピー）へ分け、他 CLI の変更で `codex` の hook 承認が失効するのを防ぐ。ルートに `.mcp.json` は置かない。
- **チャネル分離**: プラグイン名（marketplace・ディレクトリ・MCP サーバー名）をチャネル別にする（[build](../../guides/build.md)）。実体化時に刻む `channel`（bundle ID）とタブの `ORBE_BUNDLE_ID` が不一致なら応えない（片方欠落時は通す）。
- **CLI ごとの導入**: `claude` はライブ参照（未導入時のみ導入）、`codex`（キャッシュ）と `agy`（ステージ）は更新時に入れ直す。利用者の無効化設定は保ち、一覧読取失敗時は導入しない。自枠照合は完全一致。
- **承認とデーモン除外**: `codex` の hook 承認は自動書込・回避しない。`orbe-report` / `orbe-mcp` は `codex` に限り起点（hook はセッション先頭・MCP はプロセスグループ先頭）の親が制御端末を持つ場合のみ応答し、別タブ環境を持つデーモン経由呼出を除外する（判定はバイナリ側に置き承認失効を防ぐ）。`claude` の背景セッションは開き直しと区別不能なため除外しない。

## MCP シム・hook・実体化

- **MCP 空サーバー**: 3 CLI とも `mcp/orbe-mcp.sh` を起動する（`codex` は `env_vars` で `ORBE_*` を転送）。Orbe 外・別チャネル・ハーネス会話（`orbecontrol` 直渡し → [harness](harness.md)）ではツール 0 個の `empty-server.pl` を起動し接続警告を防ぐ。
- **hook と実体化**: 端末通知非対応タブでは hook が状態を決める（`orbe-report` 待機上限は最短打ち切り `codex` 1 秒に合わせる）。毎起動、同梱物を state フォルダ配下の安定パス（[persistence](../platform/persistence.md)）へ原子的実体化する。隔離インスタンス（`ORBE_STATE_DIR`）は CLI 設定保護のため実体化・登録・オンボーディングを一切行わない。
- **指紋ベース無音登録**: オンボーディングは 1 件以上成功かつ失敗 0 件で導入済みと CLI 別指紋（全体 SHA-256）を記録し、以後は未記録または指紋不一致の検出 CLI のみ無音登録する（[launch](launch.md)）。
