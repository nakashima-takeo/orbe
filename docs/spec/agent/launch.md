---
title: エージェント起動
description: claude・codex・agy・harness の検出・起動・カスタムコマンド・初回入力・再開の契約
updated: 2027-01-02
---

# エージェント起動

エージェントをワンアクションで起動済みタブとして開く機構。外部 CLI は `claude` / `codex` / `agy`（優先順固定）、GUI 導線では `harness`（[harness](harness.md)）を末尾に常設する。初回起動時は言語選択後にオンボーディング（[plugin-package](plugin-package.md)）へ進む。

## 検出と利用可能集合

- 子プロセス `PATH` で絶対パス解決し検出済みのみ記憶する（未検出は非キャッシュ）。検出完了をプラグイン無音登録と ACP アダプタ自動導入の契機とする。
- 外部 CLI は「検出済み ∪ カスタムコマンド設定済み」。制御 API（[api](../control/api.md)）・[cli](../control/cli.md)・オンボーディングは外部 CLI のみ対象とし、GUI（⌘⇧A / ⌘⇧C / タブ追加 / [worktree](../palette/worktree.md) / `default-agent`）は末尾に `harness` を加える（初回検出前かつ `"harness"` 非明示時は既定未確定）。登録したデバイスからの[会話の開始](../control/start.md)は、会話に使える CLI があるときだけ `harness` を加える。

## 起動・初回入力・再開

- 既定は絶対パス＋`PATH` 注入で直接起動し `argv[0]` 破損を防ぐ。`codex` には `--no-daemon`、`agy` には `--dangerously-skip-permissions` を付与する。フォルダ信頼と hook 承認の確認は、省く引数を使わず、Orbe が代わりに答えることもしない。
- **worktree への信頼の引き継ぎ**: Orbe が新しく判断するのではなく、利用者がリポジトリを信頼すると答えた結果を、その worktree でも使う。`claude` と `codex` は自分でそう扱うが、`agy` は worktree を別のフォルダとして扱う。そこで `agy` に限り、worktree の最上位のフォルダで始めるか再開するときに、その起動に限って worktree を信頼済みとして渡す。最上位に限るのは、`agy` が本体のリポジトリでも、信頼済みのフォルダの下の階層で始めると確認を出すためで、worktree だけを緩くしない。渡すのは、本体のフォルダの実際のパスが `agy` の設定の `trustedWorkspaces` の項目と文字列で一致し、worktree と本体が互いを指していて、`agy` が 1.5.32 以上だと確かめられたときだけにする。そろわないときは、`agy` の確認がそのまま出る。他人の PR から作った worktree も対象なので、そこに置かれた hook と MCP サーバーも、`agy` では確認なしで動く。利用者の設定は読むだけで書かない。
- カスタム起動コマンド（`agent-command-*`・[settings](../palette/settings.md)）は `/bin/sh -c -- '<cmd> "$@"' _` で実行し必須引数を自動挿入しない。2 段構文検証（同期字句＋`/bin/sh -n`）を通し、外部起動（前面化なし）を含む全経路へ適用する。
- 初回入力は `claude`/`codex` で `-- <入力>`、`agy` で `-i <入力>` へ安全引用し、`harness` は接続確立後に自動送信する（[harness-stream](harness-stream.md)）。
- 再開にも初回入力を添えられる（登録したデバイスからの[次の指示](../control/instruct.md)）。同じ引用で再開引数の後ろに置き、`agy` は 1.5.32 以上を前提とする。
- 再開は休眠タブ起床の 1 か所で実効設定と現在 `PATH` から組み立てる（未解決時は通常シェル・[persistence](../platform/persistence.md) に `unresolved`）。セッション ID は非空・先頭 `-` 不可・英数字と `-`/`_`/`.` のみ・255 バイト以下・`.`/`..` 不可に限定する。
- パレット・メニュー（[chrome](../chrome/chrome.md)）からの既定変更は実効値を決める層（workspace 上書きまたは global）へ書く。
