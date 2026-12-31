---
title: エージェント通知の配管・会話名と送った文の解決・通知音
description: CLI の hook 報告と端末状態通知の集約配管、ローカル記録からの会話名・送った文の 3 値解決、非視認タブの通知音契約
updated: 2027-01-01
---

# エージェント通知の配管・会話名と送った文の解決・通知音

エージェント CLI の hook 報告と端末状態通知（OSC 7501）を[端末ホスト](../terminal/host.md)経由で受け、タブ状態・セッション ID・文言保持、ローカル記録からの会話名と送った文の解決、画面外通知音を担う配管（Orbe 再起動中も報告を失わない）。配布物は [plugin-package](plugin-package.md)。

## tab identity と環境分離

- タブ起動時に接続情報（所有 `ORBE_SOCK`・同梱 `bin/` 前置 `PATH`）とタブの印（`ORBE_TAB`・`ORBE_REPORT_BIN`・`ORBE_MCP_BIN`〔`ORBE_SOCK` 注入時のみ〕・`ORBE_BUNDLE_ID`）を注入（ソケット未所有時は `ORBE_SOCK`/`ORBE_MCP_BIN` 非注入で別 Orbe 誤操作を防止）。ハーネス（[harness](harness.md)）とジョブ（[jobs](../platform/jobs.md)）には接続情報のみ渡す。
- 別 Orbe 配下から起動された Orbe は注入対象 `ORBE_*`・`ORBE_SHELL_ID`・`ORBE_JOB_*` と `.app/Contents/MacOS` の `PATH` を除き、`GHOSTTY_SHELL_FEATURES` を空にして親への誤報告を防ぐ（[libghostty](../terminal/libghostty.md)）。報告形式は異版共存のため項目追加のみ。

## `orbe-report` の契約

- `ORBE_TAB`・`ORBE_SOCK` 欠落や接続不能時は即 no-op（終了コード常に 0）。順序保証のため端末ホストが並べ終えるまで最大 0.5 秒待機する。
- `codex` デーモン経由、サブエージェント実行中（`claude` の `agent_id`、`agy` の `conversationId != rootConversationId`）、非対話起動（`claude -p` 相当・`codex exec`/`review`）は接続前に落とす（判別不能時は通す）。`claude` のサブエージェントのツールの終わりだけは、状態の報告とは別の形で送る（[claude の確認](claude-requests.md)が使う）。
- セッション ID は[再開規則](launch.md)を満たす最初の候補のみ採用する。`done` でも bg 作業残存時は `working` へ読み替えつつ、応答終了と応答文を別項目（`completion`）で付す（非対応旧版の誤完了を防ぐ）。文言と終了理由は無害化し出所（通知／ツール）を付す。

## 端末状態通知（OSC 7501）と hook の統合

端末ホストが問い合わせへ応答し、OSC 7501・シェル統合・hook 報告を単一順序で保持する（`id` 付き通知は破棄）。通知非対応タブは hook のみで決める。

| CLI | 通知が決めるもの | hook 報告が決めるもの |
|---|---|---|
| `claude` | 動き続けているか・待ち・終わった応答の完了確定・中断 | 作業の始まり・会話の始まりと終わり・会話 ID・文言 |
| `codex` / `agy` | 状態 | 会話 ID・完了応答文・質問文 |

- **`claude` の実行段階と応答の終わり**: 端末通知で実行段階（作業中・待ち・終わり）を保ち（hook 未着タブでも段階のみ覚え通知単独でエージェントは作らない）、作業中／待ち中の応答終了 hook は応答文を預かって `done` 通知で確定する（追加指示や bg 作業の続きがある間は `working` 維持）。中断は `idle` 通知で `idle`、`error` は預かり破棄（API エラー報告は `done`）。段階が終わりの間は終了時刻以前の遅延 `working`/`waiting` を捨てる。
- **`claude` の待ち**: 待ち中は hook の状態更新を抑止し（会話 ID・応答終了・`clear` は取り込む）、待ち終了前の `waiting` と終了後 5 秒以内の遅延 `Notification` を捨てる。コマンド終了と端末全リセットでも待ちを終わらせる。まだ画面に出ていない[サブエージェントの許可](claude-requests.md#バックグラウンドのサブエージェントの許可)がある間は、ここで決めた状態によらず `waiting` を見せる。
- **`codex`・`agy`**: 通知のみで存在を認め `error` は失敗文言付き `done` へ揃える。`clear` では消さずシェル復帰で状態を消去（会話 ID は保持）、既読後の再送 `done`/`error` は無視する。質問は hook 優先、`agy` 完了に断片通知は付けない。

## 状態保持・検証・ハーネス境界

- 状態語は `idle` / `working` / `waiting` / `done` / `clear`。`clear` で報告と同一性（CLI 名・session ID）を消し、同一性は同 CLI 間のみ有効 ID を継ぐ（別 CLI は旧 ID 破棄）。休眠チケットは変異させない。
- Orbe 入口でも全項目を再検証して不正報告を破棄し、同一状態中はツール由来文言を非ツール由来で上書きしない。
- 変化時刻は実変化時のみ進め、再起動時は預け値（[persistence](../platform/persistence.md)）から無音復元する。蓄積報告は最終値のみ反映し（通知・`agent_state`〔[api](../control/api.md)〕最大 1 回、寿命ログは同一性切替ごと）、`done` 消費とリセットは同一性・時刻を保ち `idle` へ戻す（リセットは `claude` の待ち履歴・応答預かり・実行段階も消去 → [chrome](../chrome/chrome.md)）。
- **入力欄を離れた印（`hasLeftInput`）**: `claude` の状態は、終了や一時停止でシェルに戻っても、会話の一覧の画面を開いても残る。入力を待つ `claude` と見分けて[指示の誤送を防ぐ](../control/remote.md#次の指示と完了の既読)ため、コマンドの終わりと端末の `clear` 通知で、状態を変えずに付ける。消すのは `claude` の `clear` 以外の端末状態通知だけで、hook 報告（背景へ移した会話からも同じタブに届く）・既読・リセットでは消さない。
- ハーネスタブはエンジン導出 4 値（[harness](harness.md)）を同タブ状態・`agent_state`（`sessionId` なし）・通知音へ投影し、状態リセットは無効化する。

## 会話名の解決

端末タブの `(CLI 名, session_id)`（再開規則適合 ID のみ → [launch](launch.md)）から既定ホーム配下の非公開ローカル記録（`claude` の project `.jsonl`〔`custom-title` 優先・`ai-title` 補完〕、`codex` の `session_index.jsonl`、`agy` の `annotations/<id>.pbtxt`）を読み取り専用参照し、無害化して表示名へ反映する（優先順位は [chrome](../chrome/chrome.md)、ハーネスは会話 DB 正本）。

- **3 値結果と退避**: **取得**（非空無害化文字列）／**不在**（未存在・空・未対応・不正 ID → 会話名を空へ戻し OSC 0/2 → cwd へ退避）／**未確定**（I/O 失敗・上限超過・書込途中異常・会話名の行の解読不能・部分走査判定不能 → 既存会話名を維持しちらつき防止）の 3 値で扱い、形式変更や欠損でも操作・描画を止めない。
- **非永続・非同期解決**: `workspaces.json` へ保存せずメモリ保持（隔離起動でも既定記録を読み取り専用参照）。読取は専用シリアルバックグラウンドで行い適用時に現在同一性一致を確認する。
- **監視と追従**: 休眠タブは初回 1 回解決のみで fd を張らず、稼働・再接続タブは `kqueue`（`EVFILT_VNODE` 非再帰・未存在時は最寄り実在祖先から段階昇格・常時ポーリングなし・`codex` 共有 1 本／`claude`・`agy` は同時上限あり）と同会話 hook 到着時再読込で追従する。追跡見直しは `SessionController` のタブ状態変化を起点とし画面更新に依存しない。
- **消去境界**: 同一性消滅・切替・画面残留終了・休眠起床の resume 未解決時は寿命ログ `closed` 記録**後**に会話名を消去（OSC 0/2 は残し、状態リセットは会話名を消さない）。終了 hook 未着や再開前・別会話 ID 保持中の維持・追従境界を受け入れる。

## 自分が送った文の読み取り

[閉じた会話 パレット](../palette/workspace.md)のために、端末の会話で自分が送った文を、会話名と同じく既定ホーム配下の非公開ローカル記録から読み取り専用で取り出す（`AgentSentMessageReader`、ハーネスは会話 DB 正本）。

- **読み取り元**: `claude`・`codex` は `history.jsonl`、`agy` は会話ごとの `transcript_full.jsonl`（隣の `transcript.jsonl` は、長い入力の途中が CLI に削られているため使わない）。`claude` 自身が処理するコマンド（`/model` など）は数えない。
- **不在の条件**: 会話名と同じ 3 値で扱い、**送った文が無いと確かめられたときだけ不在**とする。1 件も取れず、無いと言い切れないときは未確定へ倒す（CLI の形式変更で、話した会話が一覧からまとめて消えるのを防ぐ）。

## 通知音

- **鳴動条件**: `waiting` / `done` への**実変化**でのみ鳴る（同状態連続・復元・フォーカス消費は鳴らない）。ジョブは確認待ちが `waiting`、他が `done` 音（再通知なし）。[見ているタブ](../palette/workspace.md)・未起動タブでは鳴らず（判定は滲み出しピル・[iPhone への通知](../control/push.md)と共通）、無人モードは通知音・試聴音・ベルを一切出力しない。
- **音源と設定**: 内蔵 12 案（その場合成・dB 等間隔音量・下限非無音）とカスタム音源の 13 択。カスタムは正規化して `sounds/`（[persistence](../platform/persistence.md)）へ WAV 取り込み（元ファイル非参照・欠落時は紋章フォールバック）、不要 WAV は「書込 → 設定更新 → 全参照突合削除」で回収。グローバル／WS 上書きを持ち発信元実効値で鳴る（[settings](../palette/settings.md)）。
