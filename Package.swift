// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Orbe",
  platforms: [.macOS("15.7")],
  dependencies: [
    // CommonMark + GFM パーサ（公式）。リリースノートの markdown を AST へ起こし SwiftUI へ描画する。
    .package(url: "https://github.com/apple/swift-markdown.git", from: "0.6.0"),
    // swift-markdown が使う cmark-gfm。PR のコメントの本文は、入れ子の深さに依らない走査で段にする（→ PrCommentMarkdown）。
    .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.8.0"),
    // アプリ内アップデート（appcast + EdDSA 署名検証 + 終了時適用）。UI は自前（SPUUserDriver 実装）。
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    // tree-sitter 本体（C API を OrbeEditorCore から直接呼ぶ）。0.26.12 以降はエラー回復が退行して大きな Swift が
    // 全体 ERROR に崩れるので exact で固定する（docs/guides/build.md）。
    .package(url: "https://github.com/tree-sitter/tree-sitter", exact: "0.26.11"),
    // 文法 14 パッケージ（16 パーサ）。javascript / css / python / yaml の exact は、新しいタグの manifest が
    // scanner.c を cwd 相対の fileExists で条件付きにしていて依存として評価すると落ち、リンクに失敗するため
    // 導入前タグへ固定。swift の exact は、生成済みの parser.c を持つのが `-with-generated-files` タグだけで、
    // SemVer ではプレリリース扱い（素のタグ 0.7.3 の方が新しい）なので、`from:` だと parser.c の無いタグに
    // 解決されるため（docs/guides/build.md）。
    .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: "0.24.8"),
    .package(url: "https://github.com/tree-sitter/tree-sitter-typescript", from: "0.23.2"),
    .package(url: "https://github.com/tree-sitter/tree-sitter-html", from: "0.23.2"),
    .package(url: "https://github.com/tree-sitter/tree-sitter-go", from: "0.25.0"),
    .package(url: "https://github.com/tree-sitter/tree-sitter-rust", from: "0.24.2"),
    .package(url: "https://github.com/tree-sitter/tree-sitter-bash", from: "0.25.1"),
    .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-markdown", from: "0.5.3"),
    .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-toml", from: "0.7.0"),
    .package(url: "https://github.com/camdencheek/tree-sitter-dockerfile", from: "0.2.0"),
    .package(
      url: "https://github.com/alex-pinkus/tree-sitter-swift", exact: "0.7.3-with-generated-files"),
    .package(url: "https://github.com/tree-sitter/tree-sitter-javascript", exact: "0.23.1"),
    .package(url: "https://github.com/tree-sitter/tree-sitter-css", exact: "0.23.2"),
    .package(url: "https://github.com/tree-sitter/tree-sitter-python", exact: "0.23.6"),
    .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-yaml", exact: "0.7.0"),
  ],
  targets: [
    // libghostty。URL のタグ ghosttykit-<SHA> が ghostty の pin（ghostty の fork の Release。タグは焼いたコミットを指す）。
    // zip には build-app.sh が .app へ同梱する share とフォントも入っている。pin の更新と改造の手順は docs/guides/build.md。
    .binaryTarget(
      name: "GhosttyKit",
      url:
        "https://github.com/nakashima-takeo/ghostty/releases/download/ghosttykit-f9a3f24a56bf05f70894e1a084809d4fffadf420/GhosttyKit.zip",
      checksum: "6a46894d36d67a5d07a248d1f18542bbcfd8b46d04dbc5be65eb4b04480c39a2"
    ),
    // state dir / control.sock の解決を 3 実行体（本体・cli・mcp）で共有する薄い土台。
    // Foundation のみ・独立ライブラリ（重い本体モジュールへ結合させないため）。
    .target(
      name: "OrbePaths",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
      name: "OrbeControlClient",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    // エージェントセッションの寿命ログ（agent-sessions.jsonl）の型・読み書き・派生を本体と `orb` CLI で
    // 共有する薄い土台。Foundation のみ・独立ライブラリ（OrbePaths と同じ理由）。
    .target(
      name: "OrbeSessionLog",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // OS のプロセス表から読むプロセスの事実と、orbe-report・orbe-mcp が呼び出しに応えるかの判定。この 2 つが共有する
    // 薄い土台。Darwin のみ・独立ライブラリ（OrbePaths と同じ理由）。
    .target(
      name: "OrbeProcess",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // 通知音の純 DSP 層（合成プリミティブ・部品語彙・カタログ・レンダラ・取り込み・数値解析）。Foundation のみで、
    // 音を出す手段を持たない（再生は Orbe 側の SoundPlayer）。Orbe 本体と dev CLI（orbe-sound）が共有する。
    // debug でも最適化して焼く: 純 DSP のループは -Onone だと 40 倍遅く、テストが分オーダーになる。
    // 代償として、このターゲットでは `assert` / `assertionFailure` が消える（stdlib が -Onone 限定で
    // 実装している）。失敗を呼び出し側へ伝えるなら throw か戻り値で表す。
    .target(
      name: "OrbeSound",
      swiftSettings: [
        .swiftLanguageMode(.v5),
        .unsafeFlags(["-O"], .when(configuration: .debug)),
      ]
    ),
    // ジョブの定義の検証（書式・条件式・ジョブどうしのつながり）、予定の計算（営業日の判定・予定の規則の期間への展開・
    // 起動できなかった回の補完）、実行の進み方の計算（運用操作・多重起動・リソースの確保）。Foundation のみで、結果は
    // 入力だけから決まる——今の時刻も Mac のタイムゾーンも引数で受け取る。違反は target の依存では防げないので、
    // .swiftlint.yml の job_core_* が検査する。
    .target(
      name: "OrbeJobCore",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    // コードエディターの中核（文書と本文の写し・言語・tree-sitter の色付け・裏の仕事・テキスト面の契約）。
    // テキストエンジンも Theme / L10n も知らない——境界は target 依存でコンパイラが保証する。
    // main と裏の仕事の間で本文や結果を渡すので Swift 6 の言語モードで検査する（取り違えがコンパイルエラーで止まる）。
    .target(
      name: "OrbeEditorCore",
      dependencies: [
        .product(name: "TreeSitter", package: "tree-sitter"),
        .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
        .product(name: "TreeSitterTypeScript", package: "tree-sitter-typescript"),
        .product(name: "TreeSitterHTML", package: "tree-sitter-html"),
        .product(name: "TreeSitterGo", package: "tree-sitter-go"),
        .product(name: "TreeSitterRust", package: "tree-sitter-rust"),
        .product(name: "TreeSitterBash", package: "tree-sitter-bash"),
        .product(name: "TreeSitterMarkdown", package: "tree-sitter-markdown"),
        .product(name: "TreeSitterTOML", package: "tree-sitter-toml"),
        .product(name: "TreeSitterDockerfile", package: "tree-sitter-dockerfile"),
        .product(name: "TreeSitterSwift", package: "tree-sitter-swift"),
        .product(name: "TreeSitterJavaScript", package: "tree-sitter-javascript"),
        .product(name: "TreeSitterCSS", package: "tree-sitter-css"),
        .product(name: "TreeSitterPython", package: "tree-sitter-python"),
        .product(name: "TreeSitterYAML", package: "tree-sitter-yaml"),
      ],
      // 上流の代わりに持つ queries（`queries/<文法>/<ファイル>`）。`LanguageRegistry` が queries の根から読む。
      resources: [.copy("Syntax/Resources/queries")],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    // テキスト面（`TextSurface`）の Metal 実装。本文を持たず、文書の写しを描画専用のスレッドが 1 コマで描く。公開は面を
    // 作る関数・面の並びを作る関数・描く用意を裏で始める関数・いくつかの面への操作を 1 つの取引にまとめる関数・並びの
    // view の型（変換中の ⌘ キーを IME へ先に渡す口。窓のキーの層の口への準拠は合成点が宣言する）だけ。main と描画スレッドの間で値を渡すので Swift 6 の言語モードで検査する。
    .target(
      name: "OrbeEditorEngine",
      dependencies: ["OrbeEditorCore"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
      name: "Orbe",
      dependencies: [
        "GhosttyKit",
        "OrbePaths",
        "OrbeSessionLog",
        "OrbeSound",
        "OrbeJobCore",
        "OrbeEditorCore",
        "OrbeEditorEngine",
        .product(name: "Markdown", package: "swift-markdown"),
        .product(name: "cmark-gfm", package: "swift-cmark"),
        .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
        .product(name: "Sparkle", package: "Sparkle"),
      ],
      // v1 土台: libghostty の C コールバックはスレッド保証が API 上不明確で、
      // Swift 6 strict concurrency では安全に表現できない（assumeIsolated は off-main でクラッシュ）。
      // main スレッド規律 + 明示ディスパッチで扱うため言語モードは 5。本格対応は後続ユニットの課題。
      swiftSettings: [.swiftLanguageMode(.v5)],
      linkerSettings: [
        .linkedFramework("AppKit"),
        .linkedFramework("Metal"),
        .linkedFramework("MetalKit"),
        .linkedFramework("CoreText"),
        .linkedFramework("WebKit"),
        .linkedFramework("CoreGraphics"),
        .linkedFramework("QuartzCore"),
        .linkedFramework("CoreVideo"),
        .linkedFramework("Carbon"),
        .linkedFramework("JavaScriptCore"),
        .linkedLibrary("iconv"),
        .linkedLibrary("stdc++"),
        .linkedLibrary("z"),
      ]
    ),
    // 外部 → Orbe 制御チャネルの MCP ブリッジ（control.sock へ転送する薄い層）。
    // GhosttyKit/AppKit に依存しない独立実行体（Foundation のみ）。
    .executableTarget(
      name: "orbe-mcp",
      dependencies: ["OrbeControlClient", "OrbeJobCore", "OrbePaths", "OrbeProcess"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // Orbe 自身を構成・操作する CLI（config / ws / tab / agent / session / harness / wait / job / calendar）。control.sock へ JSON-RPC を
    // 直接送る。.app 同梱時は Contents/Resources/bin/orb へ改名され、タブの PATH で bare `orb` に解決する。
    // GhosttyKit/AppKit に依存しない独立実行体（Foundation のみ）。
    .executableTarget(
      name: "orbe-cli",
      dependencies: ["OrbeControlClient", "OrbePaths", "OrbeSessionLog", "OrbeJobCore"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // エージェント hook → Orbe の状態報告 CLI（.app 同梱・env で位置を指される）。
    // 制御ソケットへ JSON-RPC 1 行を送る薄い独立実行体（Foundation のみ）。
    .executableTarget(
      name: "orbe-report",
      dependencies: ["OrbeControlClient", "OrbeProcess"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // 通知音の制作ループ用 dev CLI（list / render / play / analyze / board）。app には同梱しない。
    // GhosttyKit/AppKit/control.sock に依存しない独立実行体（Foundation + OrbeSound のみ）。
    .executableTarget(
      name: "orbe-sound",
      dependencies: ["OrbeSound"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // テストの作業ディレクトリとテストの境界（`TestScratch`）・ポインタを差し替えられる窓（`PointerWindow`）・条件の
    // 成立や main の進みを待つ処理（`RunLoopWait.swift`）。全テストターゲットが共有する。SwiftPM にテスト専用の非テスト
    // ターゲットの種別は無いので通常ビルドにも入るが、製品にはリンクされない。
    .target(
      name: "OrbeTestSupport",
      path: "Tests/OrbeTestSupport",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // テスト用の決定論的フェイク ACP エージェント。.app には同梱しない。
    .executableTarget(
      name: "orbe-fake-acp",
      path: "Tests/OrbeFakeACP",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbeSoundTests",
      dependencies: ["OrbeSound", "OrbeTestSupport"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbeSoundCliTests",
      dependencies: ["orbe-sound", "OrbeTestSupport"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbePathsTests",
      dependencies: ["OrbePaths", "OrbeTestSupport"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbeSessionLogTests",
      dependencies: ["OrbeSessionLog", "OrbeTestSupport"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbeJobCoreTests",
      dependencies: ["OrbeJobCore"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbeEditorCoreTests",
      dependencies: ["OrbeEditorCore", "OrbeTestSupport"],
      resources: [.copy("Fixtures")],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbeEditorEngineTests",
      dependencies: ["OrbeEditorEngine", "OrbeEditorCore", "OrbeTestSupport"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbeTests",
      dependencies: [
        "Orbe", "OrbeEditorCore", "OrbeEditorEngine", "OrbeTestSupport", "orbe-fake-acp",
      ],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "OrbeReportTests",
      dependencies: ["orbe-report", "OrbeTestSupport"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
  ]
)
