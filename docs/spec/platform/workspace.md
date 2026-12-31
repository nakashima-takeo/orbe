---
title: workspace
description: 名前付きコンテナの状態所有・一意な ID/タブ番号・保持切替・常設 Home・ハーネス信頼境界の契約
updated: 2026-12-31
---

# workspace

プロジェクトごとにタブ・root path・設定を束ねる名前付きコンテナ。表示は常にアクティブ 1 つのみ（UI は [palette/workspace](../palette/workspace.md)）。ドメイン状態・非画面制御・画面反映を 3 型で分担する（[layout](../chrome/layout.md)）。

- **`SessionStore`（純粋型）**: workspace 配列・画面状態・Home と固定タブの組を所有し、配列 CRUD・選択・MRU 退避を純メソッドで判断して outcome を返す。
- **`SessionController`**: `SessionStore` を所有し、タブ／WS 操作・起床・連付け替え・採番・永続復元と端末照合（[persistence](persistence.md)）・設定適用・端末タブの会話名追跡・閉じた会話の記録の読み取り・ハーネス／ジョブ会話タブ操作（確認待ち裏オープン・終了時自動閉鎖・Home 交代・書きかけ保存）・制御 API 応答・worktree 前回ベース保持を担う（通知・未読は内包 `AttentionController` へ委譲）。画面部品に触れず**ウィンドウ無しでも動作**し、`SessionChange` で変化を通知する。
- **`WindowController`**: `SessionChange` を受けてビュー mount/reparent・focus・chrome 投影・確認シート・ウィンドウ必須の制御 API 動詞を担う。

## ID・タブ番号・保持切替

- **workspace ID**: 単一の不変 UUID（改名・root 変更・再起動で不変、再利用禁止）。[制御 API](../control/api.md)・MCP・`orb`・永続（[persistence](persistence.md)）の全参照を統一し、復元重複は先着維持・後続再採番する。
- **タブ番号**: 端末・ハーネス共通の単調増加正整数（再利用禁止・`ORBE_TAB`/API 宛先と一致）。末尾番号を永続化し、新規・復元（[palette/workspace](../palette/workspace.md)）・再開・Home 固定タブ交代で採番する。復元時の重複・稼働中端末衝突は未起動側を振り直す。
- **保持と分離**: 0 タブも削除せず空状態を表示しシェルを自動起動しない。非アクティブ面は keep-alive、非可視端末は描画のみ停止する（[terminal/core](../terminal/core.md)）。タブの `activated`（中身起動）と画面部品は別事実とし、`active`・`activated`（非永続導出）・`lastUsedAt`（MRU）を独立管理する。
- **段階起床と削除**: 前面化時は選択即時・隠れ端末を tick 毎 1 枚起動する（復元ハーネスは休眠維持）。背景新規や裏オープン（`select: false` の `spawn`・登録したデバイスからの[会話の開始](../control/remote.md#会話の開始)・確認待ちジョブ会話タブ → [jobs](jobs.md)）はその 1 枚のみ選ばずに起こす（空前面のみ即時選択）。ホスト停止時は端末のみ休眠復帰させ、アクティブ削除時は MRU 遷移と孤立設定・ジョブ履歴回収を行う。

## Home・信頼境界・設定上書き

- **常設 Home**: 「Home」（日英共通）を `SessionStore` の単一 ID でちょうど 1 つ保証する。閉じられない固定ハーネスタブを 1 枚持ち（[chrome/layout](../chrome/layout.md)）、接続開始で番号を保ち並びへ移行・交代する。
- **専用フォルダと制限**: Home の root はチャネル固有フォルダ（`~/orbe/`・`~/orbe-dev/`・隔離 `home/` → [build](../../guides/build.md)）を毎起動導出・作成し、[agent/harness](../agent/harness.md) 拡張カタログのユーザー層単発（エージェント・スキル・外部 MCP・フック）を兼ねる。Home と最後の通常 workspace は削除不可、Home は root 変更不可（改名可）。
- **信頼境界と設定上書き**: 実在フォルダを持つ一覧上の workspace（Home 含む）がハーネス信頼の根拠となる。追加・root 変更の全経路は人の意思表示を要件とし、削除・変更で失効する。全体専用 2 キー以外の全設定（[config](config.md)）を均一層で上書きでき（アイコンマップのみ全体置換）、`applyActiveWorkspaceConfig()` で一括反映する。
