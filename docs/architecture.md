---
title: 全体構成
description: 実行体・制御チャネル・state dir・モジュール構成・環境変数・外部依存の一望図
updated: 2027-01-02
---

# 全体構成

Orbe は GUI 本体・端末ホスト・同起動ヘルパー・CLI 4 種の計 7 実行体（＋ dev 専用 `orbe-sound`）をルートの SwiftPM パッケージ（`Package.swift`）でビルドする（Xcode プロジェクトなし）。iPhone アプリ（`ios/`）だけは、専用の Xcode プロジェクトでビルドする。

## 実行体と接続

```mermaid
flowchart LR
    subgraph app ["Orbe.app（GUI 本体）"]
        GK["GhosttyKit（libghostty）"]
        CS["ControlServer / control.sock"]
    end
    ORB["orb（全タブ PATH）"] -->|JSON-RPC| CS
    MCP["orbe-mcp（MCP ブリッジ）"] -->|JSON-RPC 転送| CS
    AI["MCP クライアント"] -->|stdio| MCP
    ZSH["zsh 補完フック"] -->|JSON-RPC| CS
    HOST["端末ホスト（host.sock / report.sock）"]
    app <-->|入出力・状態報告・端末一覧| HOST
    REP["orbe-report（agent hook）"] -->|状態報告| HOST
    REQ["orbe-request（claude の hook）"] -->|確認の始まり| HOST
    REQ -->|中身と答え| CS
    app --- STATE[("state dir")]
```

| 実行体 | 役割 | spec |
|---|---|---|
| `Orbe.app` | GUI 本体（`orbe-app` → `Orbe`）。libghostty 静的リンク・Metal 描画 | [terminal/core](spec/terminal/core.md) |
| `OrbeTerminalHost.app` | 画面なしでシェルを動かす端末ホスト（`orbe-terminal-host`・AppKit 非依存） | [terminal/host](spec/terminal/host.md) |
| `orbe-terminal-host-launcher` | 端末ホストを起動して PID を返すヘルパー | 同上 |
| `orb` | Orbe 操作 CLI | [control/cli](spec/control/cli.md) |
| `orbe-report` | エージェント hook から端末ホストへ状態を報告 | [agent/notify](spec/agent/notify.md) |
| `orbe-request` | claude の確認に、登録したデバイスが答えるのを待つ hook | [agent/claude-requests](spec/agent/claude-requests.md) |
| `orbe-mcp` | MCP（stdio）を制御チャネル／ハーネス中継へ転送 | [control/api](spec/control/api.md) |
| `orbe-sound` | 通知音制作 CLI（dev 専用・非同梱） | [agent/notify](spec/agent/notify.md) |

- **外部操作の集約**: `orb`・MCP・補完は `control.sock` の JSON-RPC 2.0 へ集約。エージェント状態報告と claude の確認の始まりは端末ホスト（`report.sock`）が受け Orbe 不在中も保持する。
- **非可視常駐と応答性**: 画面閉鎖中（`⌘Q`/`✕`・ログイン起動・`--background` → [chrome/layout](spec/chrome/layout.md)）も本体・端末ホスト・制御 API・ジョブは稼働継続し、起動から終了まで `.latencyCritical` 付きで App Nap を抑止する（スリープは妨げず、非可視時は描画・時刻表示のみ停止 → [terminal/core](spec/terminal/core.md)・[chrome](spec/chrome/chrome.md)）。
- **起動順序**: ① 制御ソケット公開・保存構成からタブ復元（未起動）→ ② 端末ホスト接続（不在起動・版違い無停止入替）→ ③ 稼働中端末を照合再接続 → ④ 残りタブ起動・追いつき後に制御 API 待受とジョブ開始（待受前接続は拒否）。更新終了・クラッシュ時は端末ホストがシェルを保持。

## state dir

`~/Library/Application Support/<bundle-id>/`（`ORBE_STATE_DIR` で隔離可）。bundle ID がチャネルごとに異なり dev / release は完全分離。

| パス | 用途 | spec |
|---|---|---|
| `workspaces.json` / `tab-ids.json` / `settings.json` / `app-state.json` / `remote-access.json` / `push-key.json` | 構成・タブ番号・設定・内部簿記・リモートデバイス登録・通知の鍵 | [platform/persistence](spec/platform/persistence.md) |
| `gui.conf` | 設定パレットが再生成する ghostty conf 最終層 | [platform/config](spec/platform/config.md) |
| `jobs/` | ジョブ DB と実行成果物 | [platform/jobs](spec/platform/jobs.md) |
| `control.sock` / `control.lock` / `instance.lock` | 制御 API ソケット・ソケット公開/削除ロック・GUI 専有ロック | [control/api](spec/control/api.md) |
| `host.sock` / `report.sock` / `terminal-host.lock` | 端末ホスト通信・状態報告ソケット・専有ロック | [terminal/host](spec/terminal/host.md) |

## モジュール構成

- `Sources/Orbe`: GUI 本体（`App/` 起動・状態、`Core/` Terminal・Git・L10n・Markdown・Shell、`Features/` 機能別、`DesignSystem/` トークン・パレット・共有部品）
- `Sources/OrbeEditorCore` / `OrbeEditorEngine`: エディター文書・構文解析・差分・Metal 描画
- `Sources/OrbeTerminalCore` / `OrbeTerminalWire` / `OrbeHostPosix` / `OrbeTerminalHost`: 端末ホストと通信層（AppKit 非依存）
- `Sources/OrbeJobCore`: ジョブ定義検証・条件式・予定計算・状態遷移の純計算層（時刻・I/O 非依存）
- `Sources/OrbePaths` / `OrbeControlClient` / `OrbeProcess` / `OrbeSessionLog` / `OrbeSound` / `OrbeAgentHook`: 共有 Foundation 層（`OrbeAgentHook` は hook の入力の読み取りと `report.sock` への書き込み、`OrbePaths` は `control.sock` 所有 PID 記録・読取、`OrbeControlClient` は送信前の接続先照合を含む）
- `Sources/orbe-app` / `orbe-cli` / `orbe-mcp` / `orbe-report` / `orbe-request` / `orbe-terminal-host` / `orbe-terminal-host-launcher` / `orbe-sound`: 実行ターゲット
- `Packages/OrbeRemoteWire`: 他パッケージ非依存の独立 SwiftPM パッケージ（デバイス側アプリが本体依存を取得せず参照可）。`watch_state` の状態型、`read_conversation` の会話型、[問い合わせ](spec/control/requests.md)の型、[暗号化した接続](spec/control/secure-channel.md)と登録の番号の計算、通知の値と暗号化（macOS 固有 API 非依存・Foundation / CryptoKit）
- `Packages/OrbeRemoteClient`: デバイス側から Mac に接続する独立 SwiftPM パッケージ（`OrbeRemoteWire` のみに依存・本体は不使用）。Mac 1 台ごとの接続の維持・再接続・要求の再送を `MacLink` に、登録を `MacRegistration` に集約し、アプリの画面から通信を切り離す。macOS でもビルドでき、本物の待ち受けに接続する確認を Mac のテストで行う
- `relay/`: 利用者の Cloudflare に置く[中継サーバー](spec/control/relay.md)のプログラム（JavaScript・依存なし）。`.app` に同梱し、Mac の設定画面から設置する
- `app/`: バンドル素材（`Info.plist`・既定 conf・テーマ・エージェントプラグイン・zsh shim・補完・整形表示シェル）
- `ios/`: iPhone アプリ（[ios/app](spec/ios/app.md)）。`Packages/OrbeRemoteClient` で Mac の `Orbe.app` に接続する（[ios/connection](spec/ios/connection.md)）。`OrbeMobile/` は値（`Model/`）・画面の状態（`State/`）・本物の Mac（`Remote/`）・見本の Mac（`Sample/`）・部品（`Components/`）・画面（`Screens/`）に分ける。[通知](spec/ios/notifications.md)の復号は、アプリに同梱する拡張 `OrbeNotificationService/` が行い、文の組み立てと鍵（`OrbePush/`）をアプリと共有する。テストは `OrbeMobileTests/` と `OrbeMobileUITests/` に置く。`.xcodeproj` はフォルダーと同期する形式で、ファイルの追加・削除では変わらない

## 環境変数（外部契約）

- **Orbe がタブへ注入**: `ORBE_TAB`（タブ ID）、`ORBE_SOCK`（所有 `control.sock`、ハーネス CLI にも渡す）、`ORBE_REPORT_BIN`、`ORBE_MCP_BIN`（`ORBE_SOCK` 注入時のみ）、`ORBE_BUNDLE_ID`、`ORBE_SHELL_ID`、`ZDOTDIR`、`ORBE_USER_ZDOTDIR`
- **Orbe が参照**: `ORBE_STATE_DIR`（隔離）、`ORBE_CHANNEL`（チャネル）、`GHOSTTY_RESOURCES_DIR`（テスト用リソース位置）
- **外部依存**: **libghostty**（`nakashima-takeo/ghostty` 固定 SHA 静的リンク） / **tree-sitter**（15 言語） / **swift-cmark**（GFM） / **WebKit**（整形表示専用） / **Sparkle**（自動更新） / **Cloudflare**（デバイスとの接続に中継サーバーを選んだときだけ。利用者のアカウントに置く） / **git・gh**（`gh` なしでも劣化動作） / **補完エンジン**（`vendor/completion-engine/`）。
- **PATH と帰属**: 子プロセス `PATH` は `Core/Shell/` がログイン対話シェルから単一解決・温存し、第三者帰属正本は `NOTICE`。
