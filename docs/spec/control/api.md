---
title: 制御 API
description: Unix socket 上の JSON-RPC 2.0 制御チャネルと MCP ブリッジ（orbe-mcp）の外部契約、エラー体系、seq 保証、境界
updated: 2027-01-02
---

# 制御 API

外部ツールやエージェントが Orbe 全体を操作する out-of-band 制御チャネル。Unix socket 上の JSON-RPC 2.0 と MCP ブリッジ（`orbe-mcp`）により、人とエージェントが同一端末・WS・ジョブを扱う（hook 報告は端末ホスト経路 → [notify](../agent/notify.md)）。正本は `ControlServer`・`orbe-mcp`。

## トランスポートと起動・応答境界

- **ソケット公開と所有検証**: `control.sock`（`0600`、`StateDir`/`ORBE_STATE_DIR` 解決 → [persistence](../platform/persistence.md)）を `control.lock` 下で権限・所有 PID 属性（`dev.orbe.control.pid`）設定後にタブ復元前へ原子公開し、端末照合・追いつき完了後に待受開始する（待受前拒否、終了時 unlink）。`sun_path`（104B）超過時は所有 PID 記録可のみ短い別名を使い、子へ渡す `ORBE_SOCK` は自身所有分に限る。
- **クライアント照合と直列処理**: `orb`/`orbe-mcp`/`orbe-request` は要求ごとに接続先実体と所有 PID を照合し、初回確認の state 実体が替われば後続を全中止する。`control.sock` の I/O・配信・タイムアウトは単一キューで直列化し AppKit・surface 操作のみ main へ hop する。1 行受信・出力滞留 8 MiB 超過は切断し、`completion_update`/`completion_end` のみ無応答。応答以外の通知行（`state_changed`）は `watch_state` 接続へ限る（[state](state.md)）。
- **画面非依存と App Nap**: 端末・WS・エージェント・ハーネス・設定・ジョブ会話表示は `SessionController` が応答し**窓不在でも動作する**（画面系 `open_file`/`open_diff`/`completion_accept` のみ `-32000 "no window"`。画面を隠している間は成功 → [terminal/core](../terminal/core.md)。窓不在の `config_set` は保存のみ）。起動〜終了まで `.latencyCritical` で App Nap 抑止（Mac スリープ非妨害）。

## エラーコード体系

- `-32700` JSON 解析不可（128 段超入れ子・NUL 含む → [harness](../agent/harness.md)）/ `-32600` 不正構造 / `-32601` 未知 method（窓有無非依存）。
- `-32602` 引数欠落・型不一致・値域外・未知キー（封筒・入れ子含む）・不正パス・定義誤り。
- `-32004` 宛先不在（tab・WS・ジョブ・問い合わせ・優先順候補・登録プラグイン等）/ `-32006` `after` 履歴外 / `-32009` 楽観ロック競合・対象不在 / `-32012`〜`-32014` デバイスの登録エラー（[remote](remote.md)）。
- `-32000` 実行不可（画面系動詞の窓不在・終了確定後の書込／`harness_plugin_*`・端末専用動詞のハーネス宛・DB 利用不可・プラグイン登録/更新/解除失敗・`prompt_agent` の busy / シェルのプロンプト / 追いつき前 / 入力不可・確認が画面に出る前の端末入出力・端末ホスト未接続・削除不可等）。

## 引数検証・ID・`fromJob`・後方互換

- **厳格検証とパス**: 接続相手（`control.sock` / 登録デバイス → [remote](remote.md)）別の単一表で許可動詞・キー・型を照合し、未知キー・型違いは `-32602` 拒否する。`cwd`/`rootPath`/`dir` は実在ディレクトリの絶対パスのみ受理し、相対・`~` 展開は送る側（[cli](cli.md)）が担う。
- **ID と `fromJob`**: tab は非再利用正整数、WS は UUID（返却大文字 36 字、入力大小不問 → [workspace](../platform/workspace.md)。既存ジョブ参照のみ削除済 WS 許容）。`fromJob: true` は有効な `ORBE_JOB_WORKSPACE` と起動時 `ORBE_SOCK` の接続先一致時のみ自動付与され、タブ生成動詞が[ジョブのタブ](../chrome/chrome.md)にする（別インスタンスへ引き継がない）。
- **異版後方互換**: [更新終了](../platform/update.md)後も旧版 `orbe-mcp` や zsh 補完が接続するため、MCP 公開動詞・`completion_*`・`quit_for_update`・`await_request_answer`・封筒キーは追加専用とし、応答は空白なし 1 行 JSON、失敗は `error.message` で伝える。`control.sock` の直置き（非リンク）と `dev.orbe.control.pid`（32-bit LE）も版を跨ぐ契約とする。

## イベントと履歴（seq）保証

- 観測は `agent_state`・`title`（画面同一の表示名実変化 → [chrome](../chrome/chrome.md)。下位変化は非発火、改名・`set_workspace_root` の実変化は発火）・`pwd`・`tab_closed` の 4 種のみ（生 PTY 除外）。全種別・全タブ横断で単調増加 `seq`（プロセス内・非永続）を振り直近履歴を保持する。
- `agent_state` は遷移時点の `value`・`message`・`sessionId`・失敗 `failed` を同梱し競合を防ぐ。端末喪失・起動失敗・画面残留終了時は `clear` を 1 回発火する。
- ハーネスの[初回送信時の接続失敗](../agent/notify.md)は、`agent_state` の `value` に `done`、`message` に表示言語に応じた文言を載せ、`sessionId` と `failed` は省略する。既読時の `value` は `clear`、`list_tabs` の `agentState` は未読時に `done`、既読後に `null` となる。
- 全成功応答最上位に `seq` を載せる。待機系（`wait_for_event`・`prompt_agent`・spawn/resume の ready）は最新でなく**一致イベントの `seq`**を返し、FIFO 順序により次の `after` での取りこぼしを防ぐ。

## 動詞カテゴリと境界

- **WS / タブ**: `list_workspaces`・`list_tabs`（`title` は画面同一の表示名、[Home](../chrome/layout.md) 固定タブ除外）・`activate_workspace`・`spawn`・`focus_tab`・`close_tab`・`open_file`・`open_diff`・WS CRUD。
- **端末入出力**: `get_tab_text`・`send_text`（bracketed paste で非実行）・`send_key`（キー割り当て非経由で libghostty-vt 符号化 → [host](../terminal/host.md)）。起動・再接続済み端末のみ作用する。claude の確認がまだ[画面に出ていない](../agent/claude-requests.md#バックグラウンドのサブエージェントの許可)間は、`control.sock` から呼ぶと、確認を画面に出して `-32000` を返す（確認の無い画面を見て送った答えが、入力欄に入ることを防ぐ）。画面に別の確認があれば拒否しない。デバイスの `get_tab_text` は、確認を出さずに今の画面を返す。
- **エージェント / セッション**: `list_agents`/`spawn_agent`/`resume_agent`/`prompt_agent`/`wait_for_event`/`session_log`/`restore_sessions`。`spawn_agent`/`resume_agent` は外部 CLI 専用（[launch](../agent/launch.md)）で既存会話を再利用する。`prompt_agent` は空入力欄のみ送り、`working`/`waiting`・追いつき前（誤承認防止）と、シェルのプロンプトに戻ったタブ（コマンドとしての実行防止。シェル統合で知るため ssh 先や tmux の中では見分けられない）は `-32000` 拒否する。まだ画面に出ていない claude の確認は、画面に出してから拒否する。エージェントを一時停止したシェルで vim などほかのプログラムを開いている間も見分けられず、依頼文はそのプログラムに入る。スクリーンリーダーモードの claude は、プロンプトの印を自分で出すので、最初のターンの後は拒否する（`send_text`・`send_key` では送れる）。
- **会話の直前やり取りと問い合わせ（socket 専用・デバイス可）**: `read_conversation` は休眠タブを起こさず直前の指示と最後の応答を返し（[last-exchange](../agent/last-exchange.md)）、`get_request` は答えを待つ質問・許可・計画の承認の中身を返す（[requests](requests.md)。答える動詞は `control.sock` に無い）。`watch_state`（[state](state.md)）とともに登録デバイスからも TCP 接続で呼ぶ（[remote](remote.md)）。
- **claude の確認（socket 専用）**: `await_request_answer` は claude の[確認に答える hook](../agent/claude-requests.md)だけが呼び、答えが決まるまで応答しない。
- **設定・補完・状態購読・更新（socket 専用）**: `config_list`/`config_set`（[settings](../palette/settings.md) 同経路）、`completion_*`（[completion](../palette/completion.md)）、`watch_state`（[state](state.md)）、`quit_for_update`。
- **ハーネス拡張（`harness_*` 13 動詞、socket 専用）**: 拡張点検（`skipped` MCP・`connectedName`・3 段階診断・登録情報）・プラグイン有効化／登録／更新／自動更新／解除・優先順・メモ・信頼参照／取消。登録・更新は非同期待機し切断時は登録取消・更新継続。MCP 非公開、信頼付与不可、環境変数・ヘッダー値・指示本文は非返却（[harness](../agent/harness.md)）。
- **カレンダー / ジョブ（`calendar_*`/`job_*`）**: ジョブ基盤が応答し定義・ドライラン・予定・起動・イベント・履歴・ログ・会話表示を扱う（[jobs](../platform/jobs.md)）。更新は `version` 楽観ロック（`-32009`）。
- **ハーネスタブと起床境界**: `list_tabs`/`focus_tab`/`close_tab`/`open_file`/`open_diff`/`wait_for_event` は両形態許可（`open_file`/`open_diff` のみ休眠 DB 正本 cwd 参照、失敗時無副作用）。端末専用 5 動詞は `-32000` 拒否、`completion_update`/`completion_end` は無応答破棄。生成動詞は背景 WS・`select: false` でも前面化せず即時起動。

## MCP ブリッジ（`orbe-mcp`）

- `.app` 同梱の Foundation stdio 層。socket 専用動詞（`config_*`・WS CRUD・`focus_tab`/`close_tab`/`open_file`/`open_diff`・`read_conversation`・`get_request`・`await_request_answer`・`completion_*`・`harness_*`・`job_export`/`job_import`/`job_open_conversation`・`quit_for_update`・`watch_state`）以外のツールを 1:1 転送する。待機中も並行応答し、エラーは `isError` へ畳む。
- **承認安全境界（`readOnlyHint`）**: 状態非変更かつ画面・出力・発言・起動引数を返さない一覧・ドライラン・ガイド系のみ `readOnlyHint: true` を付与する。
- **注入と透過中継**: 端末タブは `ORBE_MCP_BIN`（[plugin-package](../agent/plugin-package.md) シム経由）、ハーネス会話は `orbecontrol` として渡し、`orb` と同じ規則で接続先解決・照合する（[cli](cli.md)）。`orbe-mcp --relay <socketPath>` は stdio と指定 socket 間の双方向バイト中継としてハーネス内部 MCP 接続に用いる。
