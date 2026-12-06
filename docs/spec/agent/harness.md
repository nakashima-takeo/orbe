---
title: ハーネス実行層（ACP クライアントと MCP 中継）
description: 外部 ACP v1 エージェント子プロセスの起動・対話・再開・終了管理と、orbe-mcp 透過中継を介した 4 ツール MCP サーバーの契約
updated: 2026-12-06
---

# ハーネス実行層（ACP クライアントと MCP 中継）

Orbe 本体から外部エージェント（`claude` / `codex` / `agy`）を端末タブを介さず ACP（Agent Client Protocol）v1 の子プロセスとして直接駆動するための低層通信基盤。既存の端末タブ起動（[launch](launch.md)）・hook 状態報告（[notify](notify.md)）・`control.sock` の制御 API（[api](../control/api.md)）とは独立して動作する。

## ACP v1 接続契約

stdio 上の改行区切り JSON-RPC 2.0 で通信し、`initialize`・`session/new`・`session/resume`・`session/prompt`・`session/set_config_option`・`session/cancel`・`session/update`・`session/request_permission` の 8 メソッドを扱う。

- **必須機能の検査と起動拒否**: 接続時にプロトコルバージョン `1`（厳密整数）、セッション再開機能（`sessionCapabilities.resume`）、およびシステムプロンプト追記機能（標準の `sessionCapabilities.systemPrompt` を優先し、無ければ `_meta.antigravity.systemPrompt.append`）を動的に検査する。いずれかが欠落している場合は、子プロセスを残留させず終了・回収したうえで接続を拒否する。システムプロンプトが空文字列のときは機能検査のみを行い、セッション作成・再開時の空追記は省略する。
- **単一 FIFO 配送とライフサイクル境界**: 内部 I/O と保留台帳の更新は専用シリアルキューに閉じ、利用者への通知（更新イベント・許可要求の起動・RPC 応答の再開・終了通知）はすべて呼び出し側指定の配送キューへ単一の FIFO で渡す。これにより直前のツール呼び出し通知より許可要求やターン完了が先行する追い越しと、コールバック内からの状態参照によるデッドロックを防ぐ。起動ハンドシェイク失敗時やキャンセル時は終了通知を発火せず、接続確立後の終了のみ 1 回通知する。
- **取消と許可応答**: ターン取消（`session/cancel`）およびエージェントからの `$/cancel_request` 受信時は、保留中の許可要求を台帳から即座に取り除いて実行中タスクをキャンセルし、接続生存中なら取消応答を 1 回だけ返す。遅延して返ったハンドラ結果は世代照合で破棄する。
- **モデル設定項目**: `configOptions` から `category: "model"` かつ `select` 型の項目を動的に解決し、非 `select` 要素は読み飛ばす。選択肢はフラット配列とグループ配列の両方を受け付ける。セッション作成・再開応答に `configOptions` が含まれない場合は、先行通知のキャッシュを維持する。
- **プロセスグループ寿命と回収順序**: 子プロセスは独立プロセスグループで起動し、停止時は `SIGTERM` 送信後に猶予を経て `SIGKILL` へ進める。リーダーの終了は回収せずに観測し、残存する孫プロセスをプロセスグループ単位で停止してから最後に `waitpid` で回収する（`pgid` 再利用による誤送信を防ぐ）。最初の停止原因のみを保持し、`stdout` / `stdin` の上限超過時は該当ストリームを即座に閉じてバッファを解放してから停止する。
- **環境変数の分離**: 子プロセスには Orbe タブ用の環境変数（`ORBE_*`）・バックグラウンド実行トークン・親エージェントセッションから継承された判定マーカーを渡さない。これにより既存 hook の誤発火や入れ子セッション誤判定を防ぐ。

## 3 CLI 差異の吸収

`claude`・`codex`・`agy` の差異は単一の定義に集約する。

| 項目 | `claude` | `codex` | `agy` |
|---|---|---|---|
| セッション開始時の `_meta` | 組み込みの `Skill` / `Agent` / `Task` / `AskUserQuestion` / `SendMessage` / `EnterPlanMode` を無効化 | なし | なし |
| システムプロンプト追記 | 標準フィールド（`sessionCapabilities.systemPrompt`） | 標準フィールド（`sessionCapabilities.systemPrompt`） | `_meta.antigravity.systemPrompt.append` |
| 自前 MCP ツール判定 | `_meta.claudeCode.toolName` が `mcp__<server>__` で開始 | `rawInput.server` が `<server>` と一致 | `name` が `mcp_<server>_` で開始 |
| 追加端末出力 | なし | `_meta.terminal_output_delta.data` | なし |

ツール呼び出し更新（`tool_call_update`）では `status` や `title` を含む各項目を省略可能として全 CLI 共通で解釈し、`claude` の完了後遅延 `tool-content`（差分やテキストのみの更新）を欠落なく上位層へ渡す。

## MCP 透過中継とソケット契約

ハーネス専用ツールは既存バイナリ `orbe-mcp` の `--relay <socketPath>` モード（[control/api](../control/api.md#mcp-ブリッジ)）を経由して Orbe 本体側の MCP サーバーへ届ける。`.app` の同梱バイナリ構成は増やさない。

- **サーバー識別名**: `harness` 固定（英小文字のみとすることで CLI 側のツール名修飾時の記号変換や既存 `orbe-agent` との衝突を避ける）。
- **1 接続 1 専用ディレクトリ・1 ソケット**: セッション接続ごとに `0700` の専用一時ディレクトリをユーザー専用一時領域（上限超過時は `/tmp`）へ原子的に作成し、配下へ `0600` の Unix ドメインソケットを配置する。これにより `AF_UNIX` の `sun_path` 上限（104 バイト）内に収め、複数インスタンス間の衝突や共有ディレクトリの参照管理を不要にする。終了時はソケットと専用ディレクトリを即時削除する。
- **half-close drain と即時切断**: クライアント側の `stdin` EOF は `shutdown(SHUT_WR)` として中継され、サーバー側は進行中の `tools/call` 応答と出力バッファを送り切ってから切断する。`notifications/cancelled` 受信時は該当呼び出しを台帳から即座に外してタスクをキャンセルし、無応答で終端する。サーバー終了・書込破損・サイズ上限超過時は drain を行わず全呼び出しをキャンセルして即時切断する。

## 4 ツールの公開境界

提供するツールは `Skill`・`Agent`・`AskParent`・`AskUserQuestion` の 4 種。ACP 経由では自前サーバー判定で自動許可するため MCP の `annotations` は付与しない。

- **親セッション**: スキルや役割の有無にかかわらず 4 ツールすべてを常時登録する。`AskParent` が親から呼ばれた場合は実行時エラーとし、`AskUserQuestion` の利用を案内する。
- **子セッション**: `AskParent` と `AskUserQuestion` は常時登録する。`Skill` と `Agent` は許可が空（ハンドラ未設定）の場合のみ未登録とする。
- **入力検証**: 未登録ツールの呼び出し、型不一致（真偽値と数値の混同を含む）、必須項目欠落、未定義項目、制約違反（`Agent.group` の空文字、`AskUserQuestion.questions` の空配列）は JSON-RPC エラー `-32602` を返す。ハンドラが送出した業務エラーは `isError: true` のツール応答として返す。
