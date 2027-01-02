# Orbe 開発ドキュメント

Orbe は作業場所の準備・エージェントの起動・状態確認をまとめて扱う macOS ネイティブターミナルと、その状態を離れた場所から見て答える iPhone アプリ。この文書は全体構成・設計仕様・開発手順への入口。インストールと基本操作は[リポジトリの README](../README.md)を参照する。

**技術スタック**: Swift 6 ツールチェーン（言語モード 5/6）/ macOS 15.7+ / SwiftPM / AppKit + SwiftUI / ターミナルエンジンは [libghostty](spec/terminal/libghostty.md)（固定 SHA・静的リンク・Metal 描画）。iPhone アプリは iOS 27.0+ / SwiftUI / 専用の Xcode プロジェクト（[ios/](../ios/)）。依存とターゲットは [Package.swift](../Package.swift)、CI は [ci.yml](../.github/workflows/ci.yml) と [ios.yml](../.github/workflows/ios.yml) を参照する。

## 地図

| 読みたいもの | 場所 |
|---|---|
| 全体像（実行体・制御チャネル・モジュール構成） | [architecture.md](architecture.md) |
| 機能ごとの設計意図・不変条件・外部契約 | 下の「spec 規約・目次」 |
| ビルド手順・チャネル・依存 pin | [guides/build.md](guides/build.md) |
| iPhone アプリのインストール・接続方法の選択・Mac の登録・通知の受け取り・緊急の停止 | [guides/iphone.md](guides/iphone.md) |
| claude の版が上がったときの確かめ方 | [guides/claude-requests.md](guides/claude-requests.md) |
| 外観の思想・契約（値の正は `Sources/Orbe/DesignSystem/`） | [design/design-system.md](design/design-system.md) |
| テストの層・容易性原則・待ち規約 | [testing/test-architecture.md](testing/test-architecture.md) |

アイデア・要望・不具合・未完了の課題は GitHub Issue、変更理由と経緯は PR 本文が持つ。

## spec 規約

`docs/spec/` にはコードやテストを読む前に知るべき判断の軸だけを置く。

- **書くもの**: 機能の目的、設計意図（なぜこの形か）、変えてはいけない不変条件・外部契約・安全境界、正本モジュールの入口。
- **書かないもの**: 分岐・エッジケース網羅、アルゴリズム細部、定数・寸法・文言の羅列、内部キャッシュ・ロック構造、変更経緯。
- **更新する時機**: 外部契約・不変条件・設計方針が変わったときだけ更新する。細かなバグ修正やリファクタはテストで担保する。
- **文体と分量**: 導入 1〜2 文＋見出し＋簡潔な箇条書き。1 ファイル 100 行前後（目安 4,000 字以内）、frontmatter は `title` / `description` / `updated: YYYY-MM-DD`。

## spec 目次

**terminal/ — ターミナル表面**

- [core](spec/terminal/core.md) — libghostty 埋め込みの土台・入力・IME・スクロールバック検索・ライフサイクル
- [libghostty](spec/terminal/libghostty.md) — 埋め込むエンジンの外部契約
- [host](spec/terminal/host.md) — 画面なしでシェルを動かす端末ホスト（プロセス・専有・通信・入れ替え）
- [links](spec/terminal/links.md) — リンクを開く（プレビュー・安全判定・開き先）

**chrome/ — GUI の枠**

- [chrome](spec/chrome/chrome.md) — 常駐バー（現在地・タブグループ・ジョブタブ・状態表示）とメニューバー投影
- [layout](spec/chrome/layout.md) — ウィンドウ構成・画面開閉・ログイン起動・照合・オーバーレイ保護・Home 固定タブ

**editor/ — エディター面**

- [shell](spec/editor/shell.md) — 面の機構（⌘E・Z 層・⌥ 透かし）と面の骨（3 画面・バー・左列・文書列・確認）
- [code](spec/editor/code.md) — 文書とテキスト面（編集・保存・外部変更・ハンク・色付け・エンジン境界）
- [search](spec/editor/search.md) — プロジェクト検索（⌘⇧F）
- [diff](spec/editor/diff.md) — 作業ツリー・ステージ済み・PR の差分表示と編集
- [source-control](spec/editor/source-control.md) — ソース管理パネル（変更・ステージ・コミット・同期・グラフ）
- [pull-request](spec/editor/pull-request.md) — PR の状態・パネル・概要・コメント・レビュー送信
- [files](spec/editor/files.md) — ファイル監視・git status・baseline・外部変更照合
- [rendered](spec/editor/rendered.md) — Markdown / SVG の整形表示

**palette/ — オーバーレイ型 UI**

- [worktree](spec/palette/worktree.md) — worktree・ブランチ・Issue・PR 選択と掃除（⌘⇧X）
- [workspace](spec/palette/workspace.md) — 共有パレット規律・workspace 切替/作成（⌘⇧S）・Attention とジョブの一覧（⌘⌘）・閉じた会話（⌘⇧T）
- [settings](spec/palette/settings.md) — 設定パレット（⌘,）
- [completion](spec/palette/completion.md) — コマンド補完ドロップダウン

**agent/ — エージェント**

- [launch](spec/agent/launch.md) — CLI 検出と起動（⌘⇧A / ⌘⇧C）
- [notify](spec/agent/notify.md) — エージェント状態報告・ローカル記録からの会話名と送った文の解決・通知音
- [claude-requests](spec/agent/claude-requests.md) — 端末のタブの claude の確認に、登録したデバイスから答える待つフック
- [last-exchange](spec/agent/last-exchange.md) — 会話ごとの直前の指示と最後の応答の全文保持（`read_conversation`）
- [plugin-package](spec/agent/plugin-package.md) — 配布プラグインパッケージ
- [harness](spec/agent/harness.md) — ACP v1 ハーネス実行層・マルチエージェント・会話の巻き戻し・拡張カタログと信頼制御
- [harness-stream](spec/agent/harness-stream.md) — ハーネス単一ストリーム UI

**control/ — 外部からの操作**

- [api](spec/control/api.md) — 制御 API（`control.sock` 上の JSON-RPC 2.0）と MCP ブリッジ
- [state](spec/control/state.md) — 全 workspace・タブの状態購読（`watch_state`）
- [requests](spec/control/requests.md) — 答えを待つ質問・許可・計画の承認の、一覧・中身・デバイスからの答え（`get_request`・`answer_request`）
- [remote](spec/control/remote.md) — ほかのデバイスとの接続（中継サーバーか Tailscale）・登録・許可動詞
- [secure-channel](spec/control/secure-channel.md) — デバイスとの暗号化した接続・登録の承認・要求の遅れの上限・端末の入出力
- [relay](spec/control/relay.md) — 中継の要求と返事、Mac とデバイスの接続を対にする決まり
- [relay-setup](spec/control/relay-setup.md) — 利用者の Cloudflare に置く中継サーバーの設置と、許可の安全境界
- [instruct](spec/control/instruct.md) — デバイスからの次の指示（実行中のエージェントへの予約・取り消し）と完了の既読
- [start](spec/control/start.md) — デバイスからの会話の開始（始める場所の候補・worktree の用意と片付け・二重実行の防止）
- [starts](spec/control/starts.md) — 始めている途中の会話と、始まらなかった会話の一覧（`starts`・`get_start`・`cancel_start`・`dismiss_start`）
- [push](spec/control/push.md) — 登録済みデバイスへの APNs 通知（送る条件・暗号化・鍵の安全境界）
- [cli](spec/control/cli.md) — `orb` CLI

**platform/ — アプリ基盤**

- [workspace](spec/platform/workspace.md) — 名前付きコンテナの保持・切替・設定上書き
- [config](spec/platform/config.md) — 設定の 3 層読み込みとテーマ
- [persistence](spec/platform/persistence.md) — 構成・DB の永続・再起動復元・端末照合・セッション寿命ログ・専有ロック
- [logging](spec/platform/logging.md) — 統合ログのカテゴリ・記録レベル・公開範囲
- [jobs](spec/platform/jobs.md) — ジョブ定義・予定計算・実行・多重起動・リソース制御
- [git](spec/platform/git.md) — Git 実行層・worktree 作成と削除
- [github](spec/platform/github.md) — GitHub 読み書き・remote 台帳・PR 解決
- [update](spec/platform/update.md) — アプリ内アップデート（Sparkle）と更新終了

**ios/ — iPhone アプリ**

- [app](spec/ios/app.md) — 登録した Mac の状態の確認・問い合わせへの答え・指示と会話の開始
- [start](spec/ios/start.md) — 会話を始める場所の選び方・始めている途中の会話・中断と送信し直し
- [connection](spec/ios/connection.md) — Mac との接続・送り直し・読み直し・登録と鍵の保存
- [notifications](spec/ios/notifications.md) — 通知の復号・宛先・押したときに開く画面・済んだ通知の消去

## 用語集

| 語 | 意味 |
|---|---|
| chrome | ターミナル surface の外側にある Orbe 自身の UI 全般 |
| surface | libghostty が描くターミナル 1 枚。`TabTerminal` が所有し `SurfaceView` に対応する |
| workspace | プロジェクトごとにタブ・作業ディレクトリ・設定を束ねる名前付きコンテナ |
| 休眠 | 構成を保持したまま中身（シェル・会話）を未起動に保つタブ状態。画面への mount 有無とは独立 |
| Attention | 起動済みエージェントの working / waiting / done を横断集約する単一情報源 |
| エージェント状態 | タブ単位の `working / waiting / done / idle` |
| チャネル | dev / release のビルド identity。bundle ID から state dir まで完全分離 |
| state dir | 永続ファイル群とソケット（`control.sock` 等）の置き場 |
| gui.conf | 設定パレットが再生成する ghostty conf の最終層（user 設定より後勝ち） |
