---
title: コマンド補完
description: zsh の zle フックと control.sock を直結し、JSC 埋め込みエンジンでカーソル下に候補を提示する
updated: 2027-01-01
---

# コマンド補完

コマンドライン入力中にカーソル下へ候補を出し `$BUFFER` を直書換する IDE 風補完。対応は zsh のみ（他シェル・tmux・ssh 先は env 不達で劣化なく無効）。

## 経路とプロトコル

`orbe-completion.zsh` を `control.sock`（[api](../control/api.md)）へ直結し `$BUFFER` / `$CURSOR` を正本とする。widget が直書換し既存フック・従来 Tab・`accept-line` を保護。

- **3 メソッド**: `completion_update`（無応答・変化時送信、単一無変化は非表示）、`completion_accept`（id 付き要求応答・Tab 継続確定 / Enter 空白なし完結確定＋再表示抑止）、`completion_end`（無応答・消去）。
- **整合**: `update` / `end` 無応答と `accept` の単調増加 `id` 厳密照合で持続接続のズレを防ぐ（切断時即再接続）。

## UI・エンジン・学習

- **UI と IME**: 非 focusable ガラスパネル（透過連動 → [config](../platform/config.md)）で first responder を維持し popup 操作は端末へ透過しない（[core](../terminal/core.md)）。IME preedit 中は popup を抑止しキーを IME へ帰属。
- **候補表示**: 種別順の仮想リストは、表示範囲の候補と選択を同じ時点の状態で描画し、選択行を表示範囲内に保つ。説明のある候補のみ詳細カードを表示。
- **エンジン**: JSC バンドル（`vendor/completion-engine/`）を専用 serial queue で非同期実行（token で stale 破棄）。JS は純関数（字句解析・走査・整形）のみ、動的 generator は Swift native がタブ cwd・子プロセス PATH・タイムアウト・プロセスグループ kill で隔離実行。
- **同期 accept と学習**: エンジンが解析事実と確定表現を返し host は main 同期で accept を組む（閉じ引用符終端・クォート付コマンド名は抑止）。種別化前に frecency 安定再ソートし**一致品質最上位（完全一致優先不可侵）**。静的＝確定コマンド列・動的＝先頭語を record/rank 共有、永続版不一致時は破棄。

## 自動有効化と境界

- **ZDOTDIR interposition**: ユーザ rc 無変更。GUI プロセス env の `ZDOTDIR`（shim）と `ORBE_USER_ZDOTDIR` を [host](../terminal/host.md) 経由で配布（ghostty shell integration 連鎖のためプロセス env 必須）。shim `.zshenv` が復元・再帰遮断し、対話シェルのみ一回限りの `precmd` で全 startup file 後に bind。
- **境界**: generator は同梱 curated spec 限定で任意ユーザ spec は非受理。`exec zsh`・`zsh -i -c`・遅延キーマップ変更プラグインには制約あり。
