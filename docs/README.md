# Orbe 開発ドキュメント

Orbe は、作業場所の準備・エージェントの起動・状態確認をまとめて扱う macOS ネイティブターミナルと、その状態を離れた場所から見て答える iPhone アプリ。この文書は構成・現状仕様・開発手順への入口。インストールと基本操作は[リポジトリの README](../README.md)を参照する。

**技術スタック**: Swift 6 ツールチェーン（言語モード 5）/ macOS 15.7+ / SwiftPM（Xcode プロジェクトなし）/ AppKit + SwiftUI / ターミナルエンジンは [libghostty](spec/terminal/libghostty.md)（固定コミット・静的リンク・Metal 描画）。iPhone アプリは Swift 6 言語モード / iOS 27.0+ / SwiftUI / Xcode プロジェクト（[ios/](../ios/)）。SwiftPM の依存とターゲットは [Package.swift](../Package.swift)、CI の lint・format・build・test は [ci.yml](../.github/workflows/ci.yml)、iPhone アプリの build・test と画面の撮影は [ios.yml](../.github/workflows/ios.yml)を参照する。

## 地図

| 読みたいもの | 場所 |
|---|---|
| 全体像（実行体・制御チャネル・モジュール構成） | [architecture.md](architecture.md) |
| 機能ごとの現状仕様 | [spec/](spec/README.md)（下に目次） |
| ビルド手順 | [guides/build.md](guides/build.md) |
| 外観の思想・トークン | [design/design-system.md](design/design-system.md)（機械可読ミラー [design/tokens.json](design/tokens.json)） |
| テストの種類と方針 | [testing/test-architecture.md](testing/test-architecture.md) |
| テスト基盤の導入メモ | [testing/test-setup.md](testing/test-setup.md) |

アイデア・要望・不具合・積んである作業は GitHub Issue が持つ。「なぜ今こうなっているか」の記録は当該変更の PR 本文が持つ。

## spec 目次

規約と領域の定義は [spec/README.md](spec/README.md)。

**terminal/ — ターミナル表面**

- [core](spec/terminal/core.md) — libghostty 埋め込みの土台（描画・入力・ライフサイクル）
- [libghostty](spec/terminal/libghostty.md) — 埋め込むエンジンの外部契約（変えられない境界）
- [host](spec/terminal/host.md) — 画面が無くてもシェルを動かし、画面の内容を保つ端末
- [host-process](spec/terminal/host-process.md) — 端末ホストを動かすアプリ（起動・1 つだけ動く仕組み・終わる条件・許可の扱い）
- [host-connection](spec/terminal/host-connection.md) — 画面と端末ホストの間の通信（画面の戻し方・送信の遅れ・終了の順序・互換）
- [ime](spec/terminal/ime.md) — 日本語 IME 入力
- [search](spec/terminal/search.md) — スクロールバック検索（⌘F）
- [links](spec/terminal/links.md) — リンクを開く（⌘ ホバーのプレビュー・開く前の 3 段の安全判定・開き先）

**chrome/ — GUI の枠**

- [chrome](spec/chrome/chrome.md) — 常駐 StatusRow（現在地・worktree ごとのタブグループ・状態インジケータ）
- [layout](spec/chrome/layout.md) — ウィンドウ構成・1 タブ 1 端末のライフサイクル・ショートカット
- [menubar](spec/chrome/menubar.md) — メニューバー投影（4 態のピル）
- [help](spec/chrome/help.md) — ヘルプオーバーレイ（⌘H）

**editor/ — エディター面**

- [faces](spec/editor/faces.md) — 面の機構（⌘E の開閉・重なり・⌥ の透かし）
- [shell](spec/editor/shell.md) — 面の骨（画面と本体・レール・エクスプローラー・タブ行・パンくず・未保存の確認・復元）
- [code](spec/editor/code.md) — 文書とテキスト面（開く/編集/保存・外部変更・色付け・ファイル内検索（⌘F）・キー）
- [search](spec/editor/search.md) — プロジェクト検索（⌘⇧F・入力しながら検索・問いの規則・対象と除外・結果から一致へ飛ぶ）
- [diff](spec/editor/diff.md) — Changes と PR の画面の diff（作業ツリー / ステージ済み / PR・インラインと並列・追従・文書の共有）
- [source-control](spec/editor/source-control.md) — ソース管理パネル（変更・ステージ・コミット・push / pull / fetch・実行中と止める・グラフ）
- [files](spec/editor/files.md) — ファイルと git（根のサービス・監視・status・版の本文と baseline・git の書き込みの入口・外部変更）

**palette/ — オーバーレイ型 UI**

- [worktree](spec/palette/worktree.md) — worktree・ブランチを選んで新しいタブを開く（⌘⇧X）
- [workspace](spec/palette/workspace.md) — workspace 切替・作成（⌘⇧S）・共有 PaletteCard 規律
- [settings](spec/palette/settings.md) — 設定パレット（⌘,）
- [attention](spec/palette/attention.md) — 対応すべきエージェントとジョブの確認待ちの一覧（⌘⌘）
- [closed-agents](spec/palette/closed-agents.md) — 閉じたエージェントの一覧と復元（⌘⇧T）
- [completion](spec/palette/completion.md) — コマンド補完ドロップダウン

**agent/ — エージェント**

- [launch](spec/agent/launch.md) — CLI 検出と起動（⌘⇧A / ⌘⇧C）
- [notify](spec/agent/notify.md) — エージェントの状態報告の配管
- [plugin-package](spec/agent/plugin-package.md) — 配布プラグインパッケージ
- [sound](spec/agent/sound.md) — 入力待ち・完了の通知音とカスタム音源

**control/ — 外部からの操作**

- [api](spec/control/api.md) — 制御 API（control.sock 上の JSON-RPC）と MCP ブリッジ
- [state](spec/control/state.md) — すべてのタブと workspace の状態の全体と、その変化（`watch_state`）
- [cli](spec/control/cli.md) — `orb` CLI
- [remote](spec/control/remote.md) — ほかのデバイスからの接続（待ち受け・登録・認証・デバイスに許す動詞）

**platform/ — アプリ基盤**

- [workspace](spec/platform/workspace.md) — 名前付きコンテナの保持・切替・設定上書き
- [config](spec/platform/config.md) — 設定の 3 層読み込みとテーマ
- [persistence](spec/platform/persistence.md) — 構成の永続と復元・resume
- [session-log](spec/platform/session-log.md) — エージェントセッションの開始・終了の記録と復元
- [jobs](spec/platform/jobs.md) — ジョブの定義の書式・検証・条件式、カレンダー・予定の計算・予定による起動・起動できなかった回の補完、実行の状態・運用操作・多重起動・リソースの確保、コマンドの実行・停止と回収、実行の参照と完了待ち、定義と履歴の保存
- [git](spec/platform/git.md) — Git 操作・worktree の作成と削除
- [shell-path](spec/platform/shell-path.md) — GUI 起動時の子プロセス PATH の解決
- [channel](spec/platform/channel.md) — dev / release ビルドチャネル
- [login-item](spec/platform/login-item.md) — ログイン時の起動（macOS のログイン項目への登録・起動の見分け方）
- [update](spec/platform/update.md) — アプリ内アップデート（Sparkle）
- [localization](spec/platform/localization.md) — UI 言語（日英）
- [licensing](spec/platform/licensing.md) — ライセンスと第三者帰属

**ios/ — iPhone アプリ**

- [app](spec/ios/app.md) — 画面・一覧の並び・答えと指示の結果・許可の表示

## 用語集

一般知識やコード読解では意味に辿り着けない、このリポジトリ固有の語だけを載せる。

| 語 | 意味 |
|---|---|
| chrome | ターミナル surface の外側にある Orbe 自身の UI 全般（StatusRow・タブ行・パレット等） |
| surface | libghostty が描くターミナル 1 枚。タブの端末（`TabTerminal`）が所有し、画面の部品 `SurfaceView`（NSView）1 つに対応する |
| workspace | プロジェクトごとにタブ・作業ディレクトリ・設定を束ねる名前付きコンテナ |
| mount / 休眠 | mount はタブの画面の部品をウィンドウ階層へ載せること。休眠タブは構成を保持し、中身（シェル・会話）をまだ起動していない状態にある（画面の部品を載せたかどうかとは別の事実）。表示から外れた起動済みタブとは異なる |
| worktree パレット | worktree・ブランチを選ぶか新しいブランチ名を打ち、エージェントを起動したタブを開くパレット（⌘⇧X） |
| Attention | 起動済みエージェントの working / waiting / done と、ジョブの確認待ちを横断集約する単一情報源とその表示面。メニューバーの要対応件数は、waiting / done のタブとジョブの確認待ちの合計 |
| エージェント状態 | タブ単位の `working / waiting / done / idle`。エージェント報告で遷移する |
| チャネル | dev / release のビルド identity。bundle ID から state まで全分離 |
| state dir | インスタンスの永続一式（workspaces.json 等）と control.sock の置き場 |
| gui.conf | 設定パレットが再生成する ghostty conf の最終層（user 設定より後勝ち） |
