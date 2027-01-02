---
title: 状態の全体と変化（watch_state）
description: 制御 API の watch_state で全 workspace・全タブ・問い合わせの初回スナップショットと差分通知を受け取り続ける外部契約
updated: 2027-01-02
---

# 状態の全体と変化（`watch_state`）

Orbe の外の画面が定期ポーリングなしで全 workspace・全タブ・[問い合わせ](requests.md)の最新状態を表示し続けるための socket 専用口（[api](api.md)）。型定義は Mac / iOS 共有の `OrbeRemoteWire`（Foundation のみ）が正本。

## プロトコルと配信境界

- **購読と差分**: 引数なしの `watch_state` 応答で現在全体（`workspaces`・`tabs`・`requests`・`seq`）を返し、以後は変化ごとに `id` なしの通知 `"method": "state_changed"`（`changed` に変更後行全体、`removed` に削除 ID。同一 ID は両方に載らず、値なし項目はキー省略）を同じ接続へ送る。同一接続で他要求も併用でき、`watch_state` 再送で全体を取り直せる。終了は接続切断。
- **最新状態追随（非蓄積）**: 最終状態は必ず届くが連続変化は統合され途中状態は飛びうる。受け取りが遅い接続には、前の変化を受け取り終えてから、その時点との差分を送るため、変化を溜めず Orbe のメモリや他接続を圧迫しない。受け取り終えたかどうかは、`control.sock` では書き込みの完了で、デバイスでは[受け取りの確認](secure-channel.md#要求の遅れの上限)で判断する。`state_changed` はイベント履歴にも乗らず `seq` も持たない（欠落不可の待機には `wait_for_event` を使う）。購読接続が無い間はスナップショットを作らない。

## 行の契約と件数

- **workspace 行**: `id`・`name`・`rootPath`・`order`（[Home](../chrome/layout.md) を含む）。
- **タブ行の基本項目**: `tabId`・`workspaceId`・`order`・`title`（画面同一の表示名 → [chrome](../chrome/chrome.md)）・`kind`（`terminal`/`harness`）・`dormant`（一覧で起こさない。ジョブ稼働中は `false`）・`heldByJob`（ジョブ実行の稼働中会話に接続中のみ `true`）・`acceptsInstruction`（登録したデバイスから[次の指示](instruct.md)を送れるか）・`queuedInstructions`（[予約した指示](instruct.md#実行中のエージェントへの予約)の `id` と文の先頭 200 文字。送る順。無ければ省く。休眠中のタブにも出る）・`startId`（[デバイスからの開始](starts.md)で開いたタブだけ）。Home の固定タブは `list_tabs` と同じく除外する。
- **タブ行のエージェント項目**: `agent`（端末は CLI 名、ハーネスは主会話 CLI。休眠会話は DB から読取。`codex`/`agy` のシェル復帰後も残り稼働を示すものではない）・`agentState`・`stateChangedAt`（UTC ミリ秒、人の既読/リセットによる `idle` では非更新）・`message`（`waiting`/`done` のみ、Attention 同一規則で表示言語。全文は `read_conversation` → [last-exchange](../agent/last-exchange.md)）。
- ハーネスの[初回送信時の接続失敗](../agent/notify.md)が未読の間は、`agentState` が `done` でも接続が成立していないため、`acceptsInstruction` は `false` となる。デバイスからの開始で初回接続に失敗した場合は、`start_conversation` の `not_started`・`failed` 応答と対応する `starts` の行にも同じ `stateChangedAt` を含める。既読後のタブ行では `agentState`・`stateChangedAt`・`message` を省略する。
- **問い合わせ行**: 答えを待つ質問・許可・計画の承認（[requests](requests.md)）。ID は `requestId`、並び順は `raisedAt` で決める。
- **開始の行**: `starts` は、登録したデバイスから[始めている途中の会話](starts.md)と、始まらなかったもの。ID は `startId`、並び順は `startedAt` で決める。`starts` とタブの `startId` は、登録したデバイスにだけ届く。`starts` は、行が無ければ項目ごと省く。
- **件数・未読の境界**: 確認待ち（`waiting`）・未読（`done`）・実行中（`working`）は `heldByJob == false` のタブのみ数える。ジョブの確認待ち（[jobs](../platform/jobs.md)）は `requests` の `job` 付きの行で渡す。1 つの会話が複数の問い合わせを出すことがあり、問い合わせの無い確認待ちもあるため、行の数は Orbe が表示するジョブの確認待ちの件数と一致しないことがある。
