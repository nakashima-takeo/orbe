---
title: 全体構成
description: 実行体と制御チャネル・state dir・Sources/ モジュール構成の一望図
updated: 2026-12-31
---

# 全体構成

Orbe は GUI 本体 1 つ・端末ホスト 1 つ・端末ホストを起動するプロセス 1 つ・CLI 3 つの計 6 実行体からなる（ほかに配布しない dev CLI が 1 つ）。すべて 1 つの SwiftPM パッケージ（`Package.swift`）でビルドされる。これとは別に、iPhone アプリが `ios/` にあり、専用の Xcode プロジェクトでビルドする（[ios/ の構成](#ios-の構成)）。個々の仕様は [spec/](spec/README.md)、ビルド手順は [guides/build.md](guides/build.md) が持つ。

## 実行体と接続

```mermaid
flowchart LR
    subgraph app ["Orbe.app（GUI 本体）"]
        GK["GhosttyKit<br>（libghostty・静的リンク）"]
        CS["ControlServer<br>control.sock"]
    end
    ORB["orb<br>（.app 同梱・全タブ PATH）"] -->|JSON-RPC| CS
    MCP["orbe-mcp<br>（.app 同梱・agent プラグインの MCP シムが exec）"] -->|JSON-RPC 転送| CS
    AI["MCP クライアント<br>（エージェント）"] -->|stdio| MCP
    ZSH["zsh zle フック<br>（補完）"] -->|JSON-RPC| CS
    HOST["端末ホスト<br>（.app 同梱の別のアプリ・タブのシェルを動かす）<br>host.sock / report.sock"]
    app <-->|シェルの入出力・状態の報告・動いている端末の一覧| HOST
    REP["orbe-report<br>（.app 同梱・agent hook が exec）"] -->|状態の報告| HOST
    app --- STATE[("state dir<br>workspaces.json / settings.json<br>app-state.json / gui.conf")]
```

| 実行体 | 役割 | 依存 | spec |
|---|---|---|---|
| `Orbe.app` | ターミナル本体。libghostty を静的リンクし Metal 描画 | GhosttyKit・swift-cmark・WebKit・Sparkle | [terminal/core](spec/terminal/core.md) |
| `OrbeTerminalHost.app` | 画面を持たずに、タブのシェルを動かし続ける端末ホスト。実行ファイルは `orbe-terminal-host` | GhosttyVt・OrbeTerminalHost（AppKit 非依存） | [terminal/host-process](spec/terminal/host-process.md) |
| `orbe-terminal-host-launcher` | Orbe に代わって端末ホストを起動し、プロセス番号を返して終わる | AppKit | 同上 |
| `orb` | Orbe 自身を操作する CLI（config / ws / tab / agent / session / harness / wait / job / calendar） | Foundation・OrbeJobCore | [control/cli](spec/control/cli.md) |
| `orbe-report` | エージェント CLI の hook から、端末ホストへ状態を報告 | Foundation・OrbeTerminalWire | [agent/notify](spec/agent/notify.md) |
| `orbe-mcp` | MCP（stdio）を制御チャネルへ転送するブリッジ | Foundation・OrbeJobCore | [control/api](spec/control/api.md) |
| `orbe-sound` | 通知音の制作ループ CLI（dev 専用・`.app` 非同梱・制御チャネルに繋がない） | Foundation・OrbeSound | [agent/sound](spec/agent/sound.md) |

GUI 本体・`orb`・`orbe-mcp`・`orbe-report`・端末ホストは `OrbePaths`（`Sources/OrbePaths/`）を共有する。state dir とソケットの解決規則を 1 箇所に閉じ、同じチャネルでビルドされた GUI と CLI が必ず同じ socket を見ることを構造で保証する薄い土台で、state dir を専有するファイルのロックと、`control.sock` の所有プロセス ID の記録・読取も持つ。`orb`・`orbe-mcp` は、制御チャネルへつなぐ `OrbeControlClient`（`Sources/OrbeControlClient/`）を共有する。送信前に[接続先を照合し](spec/control/api.md#トランスポート)、1 つの要求を 1 つの接続で送って応答の 1 行を受け取り、接続が切れてもプロセスは終わらず、理由を返す。JSON の中身は扱わない。端末ホストを起動するプロセス・`orbe-report`・`orbe-mcp`・GUI 本体は、動いているプロセスの情報を読む `OrbeProcess`（`Sources/OrbeProcess/`）を共有する。起動引数と環境変数の読み取りと、hook や MCP サーバーを起動した CLI の見分けを 1 箇所に置く。`orb` と `orbe-mcp` は、ジョブの値を `OrbeJobCore` の `JSONValue` で読み書きし、小数を書き換えずに渡す。GUI 本体と `orbe-sound` は `OrbeSound`（`Sources/OrbeSound/`）を共有し、通知音は両者で同じ合成定義から鳴る。

端末ホストは、Orbe の通常の終了と一緒に終わる。[更新のための終了](spec/platform/update.md#更新のための終了)のときと、Orbe だけが落ちたときは、シェルを動かしたまま残り、次に開いた Orbe がつなぎ直す。Orbe の起動は、次の順に進む。

1. 制御チャネルのソケットを公開し、保存した構成からタブを並べる。シェルはまだ起動しない（[platform/persistence](spec/platform/persistence.md)）。
2. 端末ホストにつなぐ。いなければ起動し、中身が同梱のものと違えば、シェルを止めずに入れ替える（[terminal/host-process](spec/terminal/host-process.md)）。
3. 動いている端末の一覧を受け取り、対応するタブをつなぎ直す（[照合](spec/platform/persistence.md#動いている端末との照合)）。
4. 残りのタブのシェルを起動する。制御チャネルの待受とジョブは、つなぎ直した端末が追いついてから始める（追いつかないときと、端末ホストを使えないときも、[照合](spec/platform/persistence.md#動いている端末との照合)が持つ）。待受を始めるまで、制御チャネルへの接続は拒否する。

**制御チャネル**が外部→Orbe の操作面で、Unix socket 上の改行区切り JSON-RPC 2.0（[control/api](spec/control/api.md)）。[登録したデバイス](spec/control/remote.md)からは、同じプロトコルを Tailscale 経由の TCP で受ける。`orb` の全サブコマンド・MCP ツール・コマンド補完（[palette/completion](spec/palette/completion.md)）がすべてここに集約される。エージェントの状態の報告だけは端末ホストが受け取り、Orbe が動いていない間の報告も持ち続ける（[agent/notify](spec/agent/notify.md)）。

## state dir

`~/Library/Application Support/<bundle-id>/` 直下（`ORBE_STATE_DIR` で隔離可）。bundle ID がチャネルごとに違うため、dev と release は state を共有せず同時起動できる（[platform/channel](spec/platform/channel.md)）。

| ファイル | 中身 | spec |
|---|---|---|
| `workspaces.json` | workspace・タブ・cwd・エージェントセッション・ウィンドウサイズ | [platform/persistence](spec/platform/persistence.md) |
| `tab-ids.json` | 最後に使ったタブの番号 | 同上 |
| `settings.json` | ユーザー設定（global 層） | 同上 |
| `app-state.json` | アプリの内部簿記（PATH キャッシュ・UI 言語など） | 同上 |
| `gui.conf` | 設定パレットが再生成する ghostty conf の最終層 | [platform/config](spec/platform/config.md) |
| `jobs/` | ジョブの DB（定義・カレンダー・リソース・実行の履歴とログ）と、実行ごとの成果物 | [platform/persistence](spec/platform/persistence.md#ジョブの-db) |
| `control.sock` | 制御チャネルの Unix socket | [control/api](spec/control/api.md) |
| `control.lock` | `control.sock` の公開と削除を 1 プロセスずつ行うためのロック | [control/api](spec/control/api.md#トランスポート) |
| `instance.lock` | state dir の専有（同時に使う GUI プロセスを 1 つに保つ） | [platform/persistence](spec/platform/persistence.md#state-ディレクトリの専有) |
| `host.sock` | 端末ホストの Unix socket | [terminal/host-connection](spec/terminal/host-connection.md) |
| `report.sock` | エージェントの状態の報告を受け取る、端末ホストの Unix socket | [terminal/host-connection](spec/terminal/host-connection.md#エージェントの状態の報告) |
| `terminal-host.lock` | 端末ホストの専有（同時に動く端末ホストを 1 つに保つ） | [terminal/host-process](spec/terminal/host-process.md#1-つの-state-ディレクトリに-1-つ) |

## Sources/ モジュール構成

```
Sources/
  Orbe/                  GUI 本体（ライブラリ）
    App/                 起動・AppState・メニュー・state dir（AppDelegate.swift ほか）
    Core/
      Terminal/          端末のインターフェース（TabTerminals・TabTerminal）と、端末ホストで動くその実装・
                         libghostty 埋め込み（SurfaceView・入力・描画）・端末ホストへの接続・端末の状態の表示
      Git/               git 実行層（AppKit 非依存）
      Localization/      日英 2 言語 i18n コア
      Markdown/          Markdown の AST 解析・HTML 化・脚注の前処理（AppKit 非依存）
      Shell/             ログインシェル由来の PATH 解決・GUI エディタ起動・
                         画面を持たないコマンドの実行と、残ったプロセスの停止
    Features/            機能単位（Agent / Attention / Chrome / ClosedAgents /
                         Completion / Control / Editor / Harness / Help /
                         Home / Jobs / LoginItem / MenuBar / RemoteAccess /
                         Search / Settings / Sound / Update / Workspace /
                         Worktree / WorktreePalette）
    DesignSystem/        トークン・パレット・共有コンポーネント（正は design/）
  OrbePaths/             state dir と各ソケット（control.sock・host.sock・report.sock）の解決、control.sock の所有プロセス ID の記録・読取、state dir・端末ホストの専有の共有土台（Foundation のみ）
  OrbeControlClient/     control.sock への接続・送信前の接続先の照合・1 往復（JSON を扱わない。Foundation・os のみ）
  OrbeRemoteWire/        登録したデバイスとの通信の値の型（watch_state が渡すタブと workspace の状態を含む）と、登録・認証の計算（macOS だけの API を使わない。Foundation・CryptoKit のみ）
  OrbeProcess/           動いているプロセスの情報（親・制御端末の有無・起動引数・環境変数）の読み取りと、CLI からの呼び出しの判定（Foundation のみ）
  OrbeJobCore/           ジョブの定義の検証・条件式の評価・予定の計算・実行の進み方の計算（今の時刻・画面・保存・外部プロセスに触れない。Foundation のみ）
  OrbeTerminalCore/      画面側と端末ホストの両方が使う値の型（起動の内容・端末の番号と設定・シェルの終了。Foundation のみ）
  OrbeTerminalWire/      画面側と端末ホストの間の通信の形・ソケットの読み書き・実行ファイルの識別子（Foundation・Security のみ）
  OrbeHostPosix/         PTY を開いてシェルを起動する関数・共有メモリを開く関数・開けるファイル数の上限を扱う関数（C）
  OrbeTerminalHost/      画面を持たずにシェルを動かし、画面の内容を保つ端末と、画面側からの接続の受け付け・専有・終わるかの判断・新しい版への入れ替え（GhosttyVt をリンクする。AppKit 非依存）
  OrbeSound/             通知音の純 DSP 層（合成語彙・カタログ・レンダラ・取り込み・解析。Foundation のみ）
  orbe-app/              GUI 本体の実行ターゲット（起動の入口を呼ぶだけ。実行ファイル名は Orbe）
  orbe-cli/              orb 実行ターゲット
  orbe-mcp/              MCP ブリッジ実行ターゲット
  orbe-report/           状態報告実行ターゲット
  orbe-terminal-host/    端末ホストの実行ターゲット（起動の引数の解釈と、終了の要求の受け取り。AppKit 非依存）
  orbe-terminal-host-launcher/  端末ホストを起動するプロセスの実行ターゲット
  orbe-sound/            通知音の制作ループ CLI（dev 専用・非同梱）
```

spec の領域フォルダ（[spec/README.md](spec/README.md)）は概ね `Features/` 配下の単位に対応する。`app/` にはバンドル素材（Info.plist・既定 conf・テーマ・エージェントプラグイン・zsh shim・補完エンジン・整形表示の殻のページ）が置かれ、`scripts/build-app.sh` が `.app` へ焼き込む。

## ios/ の構成

iPhone アプリ（[ios/app](spec/ios/app.md)）は、Mac 版の実行体とつながらず、コードも共有しない。

```
ios/
  OrbeMobile.xcodeproj/  Xcode プロジェクト。フォルダーと同期する形式なので、ファイルの追加・削除では変わらない
  OrbeMobile/
    Model/               Mac・workspace・タブ・問い合わせの値、Markdown を見出しや段落に分ける処理、相対時刻
    State/               画面の状態（AppState）、一覧の並び、検索、質問への答え
    Sample/              見本の Mac（データの唯一の持ち主）と、見本の画面の一覧
    Components/          色・印・共有の部品
    Screens/             画面
  OrbeMobileTests/       自動テスト
  OrbeMobileUITests/     画面を操作する自動テスト
```

画面は、`Sample/` の `SampleMacs` が持つ値を表示し、答え・指示・開始・既読・登録・解除をそこへ渡す。画面の側は、Mac のデータのコピーを持たない。一覧の行と、開いたときの中身は別の型で、中身は、タブか問い合わせを指定して取得する。

## 環境変数

Orbe が**タブへ注入する**もの（外部契約。CLI・hook・補完が読む）:

| 変数 | 意味 | spec |
|---|---|---|
| `ORBE_TAB` | タブ自身の ID | [agent/notify](spec/agent/notify.md) |
| `ORBE_SOCK` | このインスタンスが所有する control.sock の絶対パス。ハーネスの会話の CLI にも渡す | 同上 |
| `ORBE_REPORT_BIN` | 同梱 `orbe-report` の絶対パス | 同上 |
| `ORBE_MCP_BIN` | 同梱 `orbe-mcp` の絶対パス。`ORBE_SOCK` を渡すタブにだけ渡す | 同上 |
| `ORBE_BUNDLE_ID` | チャネル identity（dev/release 判別） | 同上 |
| `ORBE_SHELL_ID` | 端末ホストがシェルを起動するたびに作る識別子 | [terminal/host](spec/terminal/host.md) |
| `ZDOTDIR` | zsh shim（補完の自動有効化） | [palette/completion](spec/palette/completion.md) |
| `ORBE_USER_ZDOTDIR` | 利用者の `ZDOTDIR`。設定されているときだけ渡し、zsh shim が復元して消す | 同上 |

Orbe が**読む**もの（利用者・スクリプトが立てる）:

| 変数 | 意味 | spec |
|---|---|---|
| `ORBE_STATE_DIR` | state dir の隔離（検証用インスタンス） | [platform/persistence](spec/platform/persistence.md) |
| `ORBE_CHANNEL` | ビルド時のチャネル選択（`build-app.sh` の入力） | [platform/channel](spec/platform/channel.md) |
| `GHOSTTY_RESOURCES_DIR` | `.app` の外で動くとき（テスト）の ghostty リソースの所在 | [terminal/libghostty](spec/terminal/libghostty.md#性質) |

## 外部依存

- **libghostty** — ghostty の fork（`nakashima-takeo/ghostty`）が固定 SHA で焼いた配布物（fork の Release）を、url と checksum の `binaryTarget` で取り込む。外部契約は [terminal/libghostty](spec/terminal/libghostty.md)。
- **swift-cmark** — リリースノート・エディターの整形表示・PR のコメント・ハーネスの本文の Markdown の解析（GFM の拡張を含む）。
- **WebKit** — エディターの整形表示の描画だけに使う（[editor/rendered](spec/editor/rendered.md)）。Web の閲覧には使わない。
- **Sparkle**（MIT） — アプリ内アップデート（[platform/update](spec/platform/update.md)）。
- **git / gh** — サブプロセスとして実行。gh は無くても劣化動作（[palette/worktree](spec/palette/worktree.md)）。
- **補完エンジン** — `vendor/completion-engine/` の prebuilt JS バンドル（[palette/completion](spec/palette/completion.md)）。

帰属の正は `NOTICE`（[platform/licensing](spec/platform/licensing.md)）。
