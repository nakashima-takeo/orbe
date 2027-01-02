---
title: 永続とセッション記録
description: state ディレクトリの所有境界・専有ロック・再起動復元と稼働中端末照合・セッション寿命ログ・SQLite DB 群の契約
updated: 2027-01-02
---

# 永続とセッション記録

再起動を跨いで作業構成・設定・会話・セッション同一性・ジョブを保全する永続層。state 所有境界・専有ロック・再起動復元・寿命ログ・SQLite DB 群の規律と破損時扱いを定める。

## state ディレクトリと所有境界

保存先は `~/Library/Application Support/<bundle-id>/`（チャネル別 → [build](../../guides/build.md)）。`ORBE_STATE_DIR` は先頭 `~/` 展開・相対パスを cwd 基準で解決し（[cli](../control/cli.md) 共通）、全 state・ソケット・隔離 `home/` を移す。

- **ロック**: `instance.lock`（GUI 専有、`StateDirLock`）・`terminal-host.lock`（[terminal/host](../terminal/host.md)）・`control.lock`（`control.sock` の公開・削除時のみ排他、[api](../control/api.md)）。
- **JSON・資産**: `workspaces.json`・`tab-ids.json`・`settings.json`・`app-state.json`・`remote-access.json`・`push-key.json`・`remote-requests.json`・`remote-starts/`・`queued-instructions.json`・`agent-sessions.jsonl`・`sounds/`・`rendered-rules/`・`gui.conf`・プラグイン・ソケット（`control.sock` / `host.sock` / `report.sock`）。
- **DB と非 DB**: `harness/conversations/`・`harness/config/`・`jobs/`（`runs/` 同居）・`last-exchanges/` と、管理アダプタ `harness/adapters/`・GitHub プラグイン `harness/plugins/`（`<識別子>/<コミット>/` 配置・参照外回収 → [agent/harness](../agent/harness.md)）を分け退避影響を閉じる。

## 専有ロック

- 同一 state の GUI は同時に 1 つに限る（JSON 上書きと `control.sock` 奪取防止）。`orb`・`orbe-mcp`・`orbe-report`・`orbe-request` は専有しない。
- `instance.lock` と `flock` は版を跨ぐ契約。OS 管理ロックのため強制終了で自動解放され子へ引き継がない。
- 専有中の後発は書込せず終了（通常・承認・ログイン項目起動〔専有前は判別不可〕は先行画面を開き前面化、`--background`・無人は何もせず終了）。ロック非対応時は専有なしで継続し、端末ホストは別ロックで独立稼働する。専有中の終了とロック取得失敗は[統合ログ](logging.md)の `state` に記録する。

## 再起動復元と稼働中端末照合

- **`workspaces.json` (`WorkspacePersistence`)**: `SessionController` が保存・復元する v5 厳格平坦形（`kind` 必須）で連のエディター・画面・検索条件を持つ（未保存・diff・開閉非保存）。デバウンス保存・終了時 flush・OS 復元抑止（無窓時も保存サイズ保持）。不在 cwd 端末はホーム等で起動しシェル報告で cwd・連が上書きされる。
- **破損退避**: 読込不能・破損・非互換原本は `*-broken-<日時>` へ退避（最新 1 件、失敗時は原位置へ書かない）。SQLite DB 群にも共通。
- **`tab-ids.json` (`TabIdSequence`)**: 払出前に同期書込して再利用を防ぐ。`{"last": N}` は版跨ぎ契約。起動時は記録・保存タブ・稼働中端末の最大値から続行。
- **稼働中端末照合 (`KeptTab`)**: [terminal/host](../terminal/host.md) 一覧取得まで新規シェルを起動せず、`WireKeptTab`（項目追加のみ、claude の `report.completion`・`report.hasLeftInput`・`notifiedWorking`、agy の待ち `questions`、claude の[出ている確認](../agent/claude-requests.md) `requests` 含む）と番号で再結合。衝突時は `ORBE_TAB` 不変の稼働中側を残し未起動側を振り直す。[control/api](../control/api.md) と [jobs](jobs.md) は照合・追いつき（上限 10 秒）後に開始。
- **休眠復元**: 端末会話名は非永続で休眠中も各 CLI ローカル記録から非同期解決。不正 `session_id` のみ素シェル化し有効値は起床時キャッシュ PATH で resume（[agent/launch](../agent/launch.md)）。ハーネスは `conversationId` を保護集合へ渡し「1 会話 = 最大 1 タブ」で選択時 DB 不変 `cwd` 正本で再結合。
- **破損保護・設定層**: `workspaces.json` 破損時は会話・送信前文を守るため起動時回収を見送り、復元後 [Home](workspace.md) を保証。`settings.json` と `app-state.json`（内部簿記）を分離し、`settingsOverride` と共通検証で不正項目のみ未設定へ落とす。
- **`remote-access.json`**: [ほかのデバイスとの接続](../control/remote.md)の設定と[接続方法](../control/remote.md#接続方法)、Mac の鍵、設置した[中継](../control/relay.md)の宛先と合言葉と、その中継が無いと分かっていること、登録デバイス（合言葉と、[通知](../control/push.md)の宛先と送った記録を含む）を保持。Mac の鍵は、Secure Enclave がある Mac では、Secure Enclave がラップした、ほかの Mac では使えないデータ。制御 API からの改変を防ぐため `settings.json` と分離し `0600` で原子的保存する。保存済み Mac ID が現在値と異なれば消去して未登録から始める（算出不能時は非変更・非待受）。接続方法の項目が無いファイルは、登録があれば Tailscale、無ければ未決定とみなす。ファイルを読めないとき、または鍵が使えないとき（初期化した Mac にバックアップを戻したなど）は、消さずに未登録から始める。
- **`push-key.json`**: [iPhone への通知](../control/push.md)の署名の鍵。登録が無くなっても残すため `remote-access.json` と分け、同じく `0600` で原子的保存する。
- **`remote-requests.json`**: デバイスの要求を[2 回実行しない](../control/start.md#結果)ための記録（公開鍵・`requestId`・動詞・結果）と、[始めている途中の会話](../control/starts.md)の行の情報。要求のたびに書くため、秘密鍵を持つ `remote-access.json` と分離する。指示の文の冒頭を含むので `0600` で原子的保存する。
- **`remote-starts/`**: [`starts` の行](../control/starts.md)がある会話の、指示の全文。要求のたびに書き直さないよう、`startId` ごとに 1 ファイルとし、`0600` で原子的保存する。起動時に、行の無いファイルを消す。
- **`queued-instructions.json`**: 会話ごとの[予約した指示](../control/instruct.md#実行中のエージェントへの予約)の文。会話の DB に入れないのは、端末のタブの会話が DB に無いためと、休眠中のタブでも会話を読み込まずに一覧に出すため。変わるたびに `0600` で原子的保存する。送った予約と取り消した予約を後からもう一度送らないよう、減らす保存に失敗したときは、ほかの予約が失われてもファイルごと消す。消すこともできなければ、取り消しと、端末のタブへの送信は行わず、予約を残す。起動時の照合の後、どのタブにも無い会話の予約を消す。`workspaces.json` を読めなかった起動では消さない。

## エージェントセッションの寿命ログ（`agent-sessions.jsonl`）

プロセス死・クラッシュ等でタブが消えても[再開可能な `session_id`](../agent/launch.md) を持つ会話同一性（command + `session_id`・WS・cwd）を保つ追記型 JSONL（30 日・5 MB 上限で起動時原子整理、書込失敗は操作を止めない）。

- **記録境界**: 獲得・起床・ID 切替で `opened`、終了で `closed`（`origin` 5 値・`reason`・閉鎖時 `title`、会話名消去は記録後）を追記し末尾行を正とする。終了済閉鎖・`session_id` 不明・非対話（[notify](../agent/notify.md)）・復元追加・再接続・**アプリ終了／ホスト停止**は書かない。判定はタブ、削除口は `SessionStore`、追記は `SessionController` の一方向分離。
- **復元**: 閉じた同一性を元 WS（`rootPath` 照合・不在時再作成 → [workspace](workspace.md)）へ休眠チケット追加（同一 `session_id` 既存はスキップ）。入口は [palette/workspace](../palette/workspace.md) と制御 API `restore_sessions`（[api](../control/api.md)）。

## SQLite DB 群の規律と役割

- **共通規律**: フォルダ単位で 1 原本・FK 有効の 1 トランザクション確定。起動時に `user_version`・`quick_check`・構造一覧を検査し旧版移行（非互換は版上げ必須）。移行失敗・上位版・I/O や占有失敗は退避せず不使用とし、破損・非 DB・形不一致のみ退避し空で再開。排他ロック保持、運転中破損は即接続解放。
- **ハーネス会話 (`HarnessConversationStore`)**: 会話・セッション・[次のターンのモデル](../agent/harness.md)・確定履歴（[巻き戻し](../agent/harness.md)以外は追記のみ）・Stash/書きかけ・履歴・候補キャッシュを保持。破損は 3 段階（構造違反＝遮断、個別 payload 不正＝該当会話拒否、キャッシュ不正＝スキップ）分離。書きかけ保存は `SessionController` 単一入口で閉鎖済・未読込・巻き戻し中を拒否し、Home 交代は現在入力文を移管（無窓時は Home 保持）。上限回収は手動会話のみ、閉鎖時書込失敗分はメモリ保持し再試行・参照へ反映。
- **ハーネス設定 (`HarnessConfigStore`)**: 信頼（リポジトリ・チーム共有 1:1 SHA-256）・プラグイン登録（ローカル／GitHub 取得元・固定コミット・自動更新、登録順が MCP 名解決順）と有効/無効・ローカル指示・読込方針・フォールバック・既定 effort を `STRICT` 15 表（版 7、v6→v7 空表移行）・生 UTF-8 照合で保持。起動時 FS 非依存全列検証、障害時は全キャッシュ破棄で登録プラグイン不使用含む安全側へ倒し、WS 削除時に関連行回収。
- **ジョブ (`JobStore`)**: 定義・カレンダー・リソース・トリガー・履歴・ログ・プロセスグループを持つ（[jobs](jobs.md)）。裏スレッド検査・回収、二重実行防止のため確定ごとにディスク書込待機。検証不能旧定義は個別読込不可。参照外ジョブ会話回収は残存プロセス停止後・DB と `workspaces.json` 正常・DB 作成開始以降に限り、WS 不在ジョブは自動削除しない。
- **直前の指示と最後の応答 (`last-exchanges/`)**: 端末タブ会話ごとの全文・省略有無・ターン ID を専用 DB へ分離保持し、退避影響をハーネス会話へ及ぼさない（[last-exchange](../agent/last-exchange.md)）。報告反映内で書込後に端末ホストへ応答し、書込失敗時はログ記録して状態反映を継続する。
