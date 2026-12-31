---
title: 状態の全体と変化
description: watch_state で、すべてのタブと workspace の今の状態を受け取り、その後の変化を受け取り続ける
updated: 2026-12-31
---

# 状態の全体と変化

タブの一覧とエージェントの状態を、Orbe の外の画面に表示し続けるための口。[制御 API](api.md) の接続で `watch_state` を送ると、応答で今の状態の全体を返し、その後は、変わった分だけを同じ接続へ送る。定期的に `list_tabs` を呼ばなくても、手元の一覧を今の状態に保てるようにするため。

## 使い方

1. `watch_state` を送る。引数は無い。応答の `result` が全体になる。
2. 以後、`"method": "state_changed"` の行が届くたびに、`params` を手元の一覧に適用する。`removed` の ID の行を消し、`changed` の行で、同じ ID の行を置き換える。同じ ID の行が無ければ足す。同じ ID が両方に入ることは無い。

`state_changed` は要求への応答ではないので、`id` を持たない。同じ接続でほかの要求も送れるので、応答は `id` で見分ける。やめるには、接続を閉じる。同じ接続で `watch_state` をもう一度送ると、全体を取り直せる。その応答の後に届くのは、取り直した全体からの変化だけになる。

```json
{"jsonrpc":"2.0","method":"state_changed","params":{
  "workspaces":{"changed":[],"removed":[]},
  "tabs":{"changed":[{"tabId":12,"…":"…"}],"removed":[9]}}}
```

`changed` の行は、変わった項目だけではなく、行の全体を持つ。値の無い項目は、鍵を省く。

## workspace の行

| 鍵 | 中身 |
|---|---|
| `id` | [workspace の ID](api.md#宛先-id) |
| `name`・`rootPath` | 名前とディレクトリ |
| `order` | 並びの位置（0 から） |

[Home](../chrome/home.md) の workspace も含む。

## タブの行

| 鍵 | 中身 |
|---|---|
| `tabId`・`workspaceId` | [タブと workspace の ID](api.md#宛先-id) |
| `order` | workspace の中の位置（0 から） |
| `title` | 画面のタブと同じ[表示名](../chrome/chrome.md#タブタイトルの解決) |
| `kind` | `terminal`・`harness` |
| `agent` | 端末のタブでは、エージェントのコマンド名。ハーネスのタブでは、主会話の CLI（`claude`・`codex`・`agy`）。エージェントがいないか、まだ決まっていなければ省く |
| `agentState` | `waiting`・`done`・`working`・`idle`。状態の報告が無ければ省く |
| `stateChangedAt` | 状態が変わった時刻（UTC・ミリ秒）。人がタブを見るか状態をリセットするかして [`idle` に変わった](../chrome/chrome.md#idle-への遷移done-のフォーカス消費とタブのリセット)ときは、更新しない。`agentState` と一緒に省く |
| `message` | 質問か承認の内容（`waiting`）、または最後の応答（`done`）。ターンが失敗したときと、ハーネスの会話が膠着したときの `done` では、それを知らせる文言。長い文は途中で切る（最後の応答の全文は、[`read_conversation`](../agent/last-exchange.md) で読む）。ほかの状態では省く |
| `dormant` | [休眠中](../platform/workspace.md)か。休眠中のタブも一覧に出し、一覧に出しても起こさない。[ジョブの実行が使っている会話](../agent/harness.md#ジョブの会話のタブ)のタブは、まだ起こしていなくても `false` |
| `heldByJob` | タブが、[ジョブが動かしている会話](../agent/harness.md#ジョブの会話のタブ)につながっているか。実行の途中でも、ステップとステップの間と、タブをまだ起こしていない間は `false` |
| `acceptsInstruction` | [登録したデバイスから次の指示を送れる](remote.md#指示の送信)か。端末のタブでは、休眠中のエージェントか、`idle`・`done` で[シェルに戻った時刻](../agent/notify.md#シェルに戻った時刻)を持たないとき。ハーネスのタブでは、ジョブの実行が会話を使っておらず、休眠中か、接続に失敗したままか、接続していて `idle`・`done` のとき |

- 含むタブは `list_tabs` と同じ。Home の[固定のタブ](../chrome/home.md#固定のタブ)は、会話を始めるまでは入力欄でしかないので含まない。
- `message` を省く条件は、[Attention](../palette/attention.md) の一覧と同じ。文言は、Orbe の表示言語で渡す。
- 休眠中の会話の `agent` は、保存した会話から読む。
- 端末のタブの `agent` は、codex・agy の場合、終了か一時停止でシェルに戻った後も残る（→ [codex・agy の状態](../agent/notify.md#codexagy-の状態)）。このとき `agentState` は省く。`agent` があることは、エージェントが動いていることを表さない。
- 端末のタブで、`agentState` が `idle` か `done` なのに `acceptsInstruction` が `false` なら、claude のコマンドが終わったか一時停止して、シェルに戻った後である。`fg` で戻していても、claude が次に状態を知らせるまでは `false` のまま。

### 件数と未読

確認待ち・未読・実行中は、`heldByJob` が `false` のタブだけを数える。ジョブが動かしている会話では、完了はジョブが受け取り、確認待ちはジョブの確認待ちとして別に数えるため。

- 確認待ち: `agentState` が `waiting`
- 未読: `agentState` が `done`。人がタブを見ると[`idle` に変わる](../chrome/chrome.md#idle-への遷移done-のフォーカス消費とタブのリセット)ので、未読を表す別の項目は無い
- 実行中: `agentState` が `working`

Orbe の[件数](../chrome/chrome.md#全-workspace-横断エージェント件数ストリップ)では、この確認待ちに、[ジョブの確認待ち](../platform/jobs.md#確認待ち)の数も足す。`watch_state` は、ジョブの確認待ちを渡さない。

## 変化の届き方

**最後の状態は必ず届くが、途中の状態は飛ぶことがある。** 続けて起きた変化は、1 回にまとめて送る。`working` から `done` を経て `idle` になったとき、`idle` だけが届くこともある。

受け取りが遅い接続には、送り終えるまで次の変化を送らず、送り終えたときに、その時点の状態との差を送る。途中の変化を溜めないので、受け取りが遅くても、Orbe のメモリもほかの接続の応答も影響を受けない。つなぎ直した後に、逃した変化を取り戻す手順も無い。`watch_state` をもう一度送れば、今の全体から始まる。

起きたことを 1 つも逃さずに待つには、[`wait_for_event`](api.md#ツール) を使う。`state_changed` は[イベントの履歴](api.md#イベントと履歴seq)に入らず、`seq` も持たない。

| 目的 | 使うもの |
|---|---|
| 今の状態を表示し続ける | `watch_state` |
| エージェントのターンの終わりなど、特定の出来事を待つ | `wait_for_event` |
