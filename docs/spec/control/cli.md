---
title: Orbe CLI
description: control.sock を直叩きする orb CLI のコマンド群、文脈解決、厳格な引数・終了コード契約、配布と PATH 境界
updated: 2027-01-01
---

# Orbe CLI（`orb`）

タブ内外から Orbe を構成・操作する Foundation 製 CLI（正本は `Sources/orbe-cli/`）。[制御 API](api.md) の `control.sock` を直叩きする薄いクライアントで、大文字小文字を区別しない FS 上の GUI 実行体 `Orbe` との衝突を避けるため `orb` 名とする。

## コマンド群の役割と境界

- **`config`（`list`/`get`/`set`/`unset`）**: [設定パレット](../palette/settings.md)同一経路で安定 kebab key を扱う。`--workspace` 省略は書込 global・読取アクティブ実効（全体専用キーへの指定は制御 API が拒否）。map 型は `unset` のみ対応。
- **`ws`（`list`/`new`/`rename`/`dir`/`switch`/`rm`）**: 位置引数 `<id|current>` で workspace を参照・操作する。
- **`tab`（`list`/`new`/`close`/`focus`/`text`/`send`/`key`）**: `close`/`text`/`send`/`key` は呼び出し元タブが接続先で特定できる場合のみ `<tab>` 省略可（別インスタンスや外部は明示必須）。`list` の人間向けセルは制御文字を空白化する。`text` は末尾改行なしの生画面出力、`send` は `--text`/`--stdin` 択一かつ非実行（実行は `key` へ分離）。
- **`agent`（`list`/`spawn`/`resume`/`prompt`）**: 外部 CLI 専用（GUI 同経路 → [launch](../agent/launch.md)、`harness` 対象外）で非前面起動。`prompt` は `<tab>` 必須（`ORBE_TAB` 非フォールバック）で空入力欄へ送り（シェルのプロンプトに戻ったタブには送らない）、応答文言のみ stdout へ出す。
- **`session`（`log`/`closed`/`restore`）**: 全 WS 横断の[寿命ログ](../platform/persistence.md)参照と事故群単位の一括復元（`--at`）。
- **`harness`（`status`/`plugin`/`agent`/`priority`/`trust`）**: `harness_*` と 1:1 対応。`plugin` は有効化・登録（先頭 `/` はローカル・他は GitHub、中断取消）・更新（中断しても継続）・自動更新・解除（ローカル本体と有効設定維持）を持つ。
  - `status`/`plugin list` は `skipped`・`as:<接続名>`・3 段階診断・取得元・直近失敗を示す。`--workspace` と `--dir`（絶対パス必須）は独立 2 軸、信頼は取消のみで人間向け出力の制御・双方向制御文字は空白化する。
- **`calendar` / `job`**: 共有カレンダーと WS 単位[ジョブ](../platform/jobs.md)の定義・ドライラン・入出力・予定・起動・イベント・監視・ログ・会話表示。更新は `--version` 楽観ロック、誤登録防止のため `set`/`dry-run`/`import` は `--workspace <id>` 明示必須（`current` 拒否。呼び出し元特定時は ID、不可時は `orb ws list` を案内）。
- **`wait`**: 低水準イベント待機。`<tab>` 省略時は `ORBE_TAB` へ落とさず全タブを監視し、`--after <seq>` で取りこぼしを防ぐ。人間向け `value` の制御文字も空白化する。

## 共通契約・文脈解決

- **コマンドの解決**　`orb` と各コマンドグループは、引数なし（exit 2）または先頭が `--help`・`-h`（exit 0）の場合、その階層の usage を標準出力に表示する。未知のコマンドは後続のヘルプ指定にかかわらず、名前を含むエラーを標準エラーに出力する（exit 2）。引数なしの `orb wait` は全タブのイベントを待つ。
- **値を取るオプション**　複数指定できるのは `harness plugin register` の `--plugin`、`wait` の `--kind`、`job run` の `--param`、`job rerun` の `--step`。それ以外は `config` の `--workspace`（ID 省略可）を含め、後続の値やヘルプ指定にかかわらず重複を拒否する（exit 2）。
- **ヘルプ**　既知のサブコマンドと `wait` では、値必須フラグの値に指定した `--help`・`-h` を値の欠落として扱う（exit 2）。オプションの値を読み取った後に `--help`・`-h` が残る場合、ソケットに接続せずにドメインの usage（`config set` は専用の usage）を標準出力に表示する（exit 0）。
- **出力と厳格検査**　全階層で `--json` を受け付ける（`seq` 透過、`config get`/`session closed` は派生出力）。未解釈のフラグや値必須フラグの空・`-` 始まりの値は exit 2（`--stdin` は 0 バイトのみ exit 2）。WS ID は UUID（大小不問、省略不可）。相対パス・`~` は `orb` が絶対展開し、実在検証は制御 API が担う（`harness` の `<absPath>` は絶対パス必須）。
- **接続先解決と所有照合**: 順は `ORBE_STATE_DIR`（`~/`・相対展開、最優先で `ORBE_SOCK` 無視）→ `ORBE_SOCK` → チャネル既定（[build](../../guides/build.md)）。起動時に実体パスを確定し `sun_path` 超過時は所有 PID 記録必須の短い別名を使う。要求ごとにソケットと所有 PID を照合し、初回 state 実体が別物へ替われば送信を中止する（exit 1 → [api](api.md)）。
- **別インスタンス隔離と `fromJob`**: `ORBE_TAB` と `ORBE_JOB_WORKSPACE` は、非空の起動時 `ORBE_SOCK` が接続先と同一ソケットを指す場合に限り有効とする（不一致や未設定時の省略エラーは接続前に exit 2）。既存ジョブ WS 順は `--workspace` → `ORBE_TAB` → `ORBE_JOB_WORKSPACE`。有効な `ORBE_JOB_WORKSPACE`（UUID）時のみ全要求へ `fromJob: true` を自動付与し[ジョブのタブ](../chrome/chrome.md)にする。

## 終了コードと配布境界

- **終了コード**: `0` 成功 / `1` RPC・接続・照合エラー、`restore` の `unknown`、`plugin register` 項目失敗、`dry-run` 誤り、`emit` 未起動 / `2` 引数・usage・`plugin register` 選択要（未登録）/ `3` 入力・確認待ち / `4` 終了・中断・異常終了 / `5` ターン失敗（`prompt` API エラー等）/ `124` タイムアウト（非 `--json` は stdout 空）。未起動・切断時も構造化エラー＋非 0。
- **同梱と PATH 分離**: `.app/Contents/Resources/bin/orb` へ同梱しタブ・ハーネス会話・ジョブの `PATH` 先頭へ前置する（global install・symlink なし）。`.app` 起動時は GUI 本体ディレクトリをタブ `PATH` から除外し `orbe` 誤打での二重起動を防ぐ（[config](../platform/config.md)・[persistence](../platform/persistence.md)）。
