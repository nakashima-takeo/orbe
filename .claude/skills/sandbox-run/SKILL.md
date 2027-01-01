---
name: sandbox-run
description: Orbe の検証用ビルドを常用インスタンスから隔離して起動し、動作確認後に終了・削除する。ship の実機確認、手元の変更の確認、制御 API を使う自動検証に使用する。
---

# sandbox-run — Orbe の隔離起動と動作確認

検証対象の Orbe 上で作業している場合も、常用インスタンスを稼働させたまま別のビルドを検証できる。`scripts/sandbox-run.sh` がアプリのコピー、state とプロセス環境の隔離、起動、煙探知、終了と削除を行う。

- **承認モード（既定）**ではウィンドウを前面に表示し、利用者が画面と操作を確認する。
- **無人モード（`--unattended`）**では利用者への承認要求を行わず、制御 API で検証する。コピーの `Info.plist` に `LSBackgroundOnly = true` を設定し、`open -n -g` で起動する。起動モードは `start` で決まり、`reopen` と `swap` は同じモードで開き直す。入力フォーカスを移さず、ウィンドウ、Dock アイコン、⌘Tab の項目、メニューバー項目を表示しない。⌘⌘ のグローバル監視、スリープ復帰時のジョブの再通知、通知音と警告音（端末ベルを含む）の出力も行わない。

Orbe は強制終了後も macOS の状態復元確認ダイアログを抑止するため、起動時に `ApplePersistenceIgnoreState = true` を既定値として登録する。ランチャーからの起動では、両モードとも起動引数 `-ApplePersistenceIgnoreState YES` がアプリとグローバルのユーザー設定に優先する。管理者の強制設定は起動引数に優先する。

## 手順

1. **対象の選択**

   無人モードの対象は、`LSBackgroundOnly` に対応してバックグラウンドで起動できる Orbe ビルドに限る。呼び出し元がバンドルを指定した場合は、その `.app` を使用する。指定がない場合は、先に `./scripts/build-app.sh` を実行し、生成された debug ビルドの `./build/Orbe.app` を使用する（[ビルド手順](../../../docs/guides/build.md)）。`start` は既存の `.app` を新旧の区別なく起動するため、前回の成果物があってもビルドを省かない。速さや滑らかさを確認する場合は `-c release` を付けてビルドする。DMG を使用する場合は同名ボリュームとの混同を避けるため、`hdiutil attach <dmg> -mountpoint <dir> -nobrowse` でマウント先を指定する。
2. **隔離起動と煙探知**
   - 承認モード（既定） `./scripts/sandbox-run.sh start [<app>] [--seed <dir>]`
   - 無人モード `./scripts/sandbox-run.sh start --unattended [<app>] [--seed <dir>]`

   `--seed` を指定すると、起動前に指定ディレクトリの内容（`workspaces.json` など）を隔離先にコピーする。元の `.app` は変更しない。

   両モードとも、煙探知では検証用のシェルタブを作成し、制御 API から入出力を確認して閉じる。選択中のタブがある場合はその選択を維持する。空の workspace では検証用タブを一時的に選択し、閉じると空の状態に戻る。

   成功時は `state_dir`、`sock`、`pid`、`build_id`、`expires_at`（自動削除時刻）、`log`、`smoke=ok` が出力される。失敗時はスクリプトが終了・削除処理を行い、非ゼロで終了する。検証や承認には進まず、失敗を呼び出し元に報告する。
3. **動作確認**
   - **承認モード**では変更箇所と確認操作、人による判定が必要な条件、ビルド構成（build-id に `-debug` があれば debug、なければ release）を簡潔に示す。debug ビルドの場合は、速さや滑らかさを判定の対象にしないことも示す。画面の build-id と手順 2 の `build_id` の一致を確認する。`AskUserQuestion` で自動削除時刻 `expires_at` を明示して承認を求める。返答時に期限を過ぎていた場合は、手順 2 から再実行して承認を求める。承認は呼び出し元が指定した範囲で後続操作（確定・マージなど）への許可とする。否認や指摘は呼び出し元へ返す。
   - **無人モード**では `./scripts/sandbox-run.sh rpc <state_dir> <method> '<params の JSON>' [<timeout 秒>]` で[制御 API](../../../docs/spec/control/api.md) を操作する。`prompt_agent` や `wait_for_event` では、`timeoutMs` を秒に換算した値より長いタイムアウトを指定する。
   - **開き直した後の動作**を確認する場合は、インスタンスの終了後に `./scripts/sandbox-run.sh reopen <state_dir>` を実行する。同じ state で起動し、制御 API の応答後に新しい `pid` を出力する。復元と、強制終了後の端末へのつなぎ直しの確認に使用する。強制終了では、`start` または直前の `reopen` が出力した `pid` に `kill -9` を送る。端末ホストとシェルは動作を続ける。稼働中のインスタンスには使用できない。
   - **新しい版への入れ替え**を確認する場合は、`./scripts/sandbox-run.sh swap <state_dir> <新しい .app>` を実行する。常用の開発版の入れ替え（`local-release`）と同じ手順で、端末を残したまま入れ替えて開き直し、新しい `pid` と `build_id` を出力する。渡した `.app` は変更しない。承認モードで終了確認の画面が表示された場合は、応答があるまで待機する。
   - `reopen` と `swap` では自動削除時刻が変わらず、`start` が出力した `expires_at` を維持する。非ゼロで終了した場合も削除処理は行わないため、手順 4 を実行する。
4. **終了と削除**

   承認・否認・検証失敗のいずれの場合も、手順 2 の `state_dir` を使って `./scripts/sandbox-run.sh stop <state_dir>` を必ず実行する。自動削除の期限は起動から 60 分。

   終了対象はインスタンスと、コピー内の端末ホスト（タブのシェルを実行する、Orbe とは別のアプリ）、それぞれから起動したプロセス（タブから独立したプロセスや、インスタンス内で起動した共有デーモンを含む）、コピー内の実行ファイルを使用するプロセス。指定先に `.sandbox` がなく、ほかのファイルやディレクトリがある場合は削除を拒否する。非ゼロで終了した場合は、残存プロセスの PID などの出力を呼び出し元に報告する。

## 隔離の範囲

- **隔離インスタンスの制御**には `scripts/sandbox-run.sh rpc` のみを使用する。手元の Orbe MCP ツールと `orb` CLI は常用インスタンスに接続する。
- **state の保存先**はコピーの `Info.plist` の `ORBE_STATE_DIR` で指定する。GUI・CLI・MCP はこのディレクトリ直下の workspace と `control.sock` を参照し、`orb` と `orbe-mcp` は継承した `ORBE_SOCK` を無視する。コピーを手動で開き直しても、`swap` で入れ替えても、隔離先・起動モード・期限は維持され、そこから起動したプロセスも含めて `stop` の対象になる。
- **シェルの設定と履歴**は、無人モードではタブのシェルに限って隔離される。タブのシェルは zsh に固定され、利用者の設定ファイルを読まず、履歴を state ディレクトリの中に書く。`PATH` は、並び順を含めて呼び出し元から引き継ぐ。次のものは隔離の対象外: 利用者の ghostty の設定（`command`・`initial-command`・`env`）による指定、タブの中で起動した zsh 以外のシェルの設定と履歴、CLI が自分で読み込むシェルの設定（`claude` は `~/.zshrc` を読み込む可能性がある）。承認モードでは、利用者のシェルの設定と履歴をそのまま使用する。
- **OS の設定**は「Orbe Sandbox」（`dev.orbe.app.sandbox`）と、端末ホストの「Orbe Sandbox Terminal Host」（`dev.orbe.app.sandbox.terminal-host`）に属する。隔離インスタンス間で UserDefaults を共有する。アクセス許可は OS がコピーの署名とも照合する。`Orbe.app` 側の署名は state ディレクトリごとに変わるため、同じビルドでも許可を求められる場合がある。端末ホストの署名は同じビルドなら変わらない。UserDefaults とアクセス許可の記録は削除後も残るため、初回の許可画面の検証には使用できない。
- **エージェントプラグイン**の実体化、各 CLI への登録、登録用のオンボーディングは隔離インスタンスでは行わない。常用の Orbe が登録したプラグインの hook・MCP が検証ビルドの `orbe-report`・`orbe-request`・`orbe-mcp` を呼び出す。`app/agent-plugin/` の変更は隔離インスタンスのエージェントに反映されない。
- **ビルドの識別**には `Info.plist` の `OrbeBuildID` を使用する。`build-app.sh` が Git の短縮 SHA を記録し、debug ビルドでは `-debug` を、未コミットの変更がある場合はさらに `+` を続ける（例: `26d69cc61-debug+`）。バージョンと bundle ID は複数のビルドで一致する場合がある。
