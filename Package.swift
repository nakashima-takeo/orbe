// swift-tools-version: 6.0
import PackageDescription

let ghosttyRelease =
  "https://github.com/nakashima-takeo/ghostty/releases/download/ghosttykit-4642e263c7d4de6b3cc62ea2c7a522725e2d0ff8"

let package = Package(
  name: "Orbe",
  platforms: [.macOS("15.7")],
  products: [
    .executable(name: "Orbe", targets: ["orbe-app"])
  ],
  dependencies: [
    .package(path: "Packages/OrbeRemoteWire"),
    .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.8.0"),
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1"),
    .package(url: "https://github.com/tree-sitter/tree-sitter", exact: "0.26.11"),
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
    .binaryTarget(
      name: "GhosttyKit",
      url: "\(ghosttyRelease)/GhosttyKit.zip",
      checksum: "a9e3862b27fdb500b30ed2b40b29451c76c0526adf574b2edee419c9ed97d4df"
    ),
    .binaryTarget(
      name: "GhosttyVt",
      url: "\(ghosttyRelease)/GhosttyVt.zip",
      checksum: "ee16ded10d38045ea7502129b20ca0c957620789eb351fb7ff0f5582200641e7"
    ),
    .target(
      name: "OrbePaths",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
      name: "OrbeControlClient",
      dependencies: ["OrbePaths"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .target(
      name: "OrbeSessionLog",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
      name: "OrbeProcess",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
      name: "OrbeSound",
      swiftSettings: [
        .swiftLanguageMode(.v5),
        .unsafeFlags(["-O"], .when(configuration: .debug)),
      ]
    ),
    .target(
      name: "OrbeJobCore",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .target(
      name: "OrbeTerminalCore",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .target(
      name: "OrbeTerminalWire",
      dependencies: ["OrbeTerminalCore"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .target(
      name: "OrbeAgentHook",
      dependencies: ["OrbePaths", "OrbeSessionLog", "OrbeTerminalWire"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .target(
      name: "OrbeHostPosix"
    ),
    .target(
      name: "OrbeTerminalHost",
      dependencies: [
        "GhosttyVt", "OrbeHostPosix", "OrbePaths", "OrbeTerminalCore", "OrbeTerminalWire",
      ],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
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
      resources: [.copy("Syntax/Resources/queries")],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .target(
      name: "OrbeEditorEngine",
      dependencies: ["OrbeEditorCore"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .target(
      name: "Orbe",
      dependencies: [
        "GhosttyKit",
        "OrbePaths",
        "OrbeSessionLog",
        "OrbeSound",
        "OrbeJobCore",
        "OrbeEditorCore",
        "OrbeEditorEngine",
        "OrbeProcess",
        "OrbeTerminalCore",
        "OrbeTerminalWire",
        .product(name: "OrbeRemoteWire", package: "OrbeRemoteWire"),
        .product(name: "cmark-gfm", package: "swift-cmark"),
        .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
        .product(name: "Sparkle", package: "Sparkle"),
      ],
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
        .linkedFramework("ServiceManagement"),
        .linkedLibrary("iconv"),
        .linkedLibrary("stdc++"),
        .linkedLibrary("z"),
      ]
    ),
    // Swift 6.4 既定の `swift-build` は、テストが参照する実行ターゲットを製品用とテスト用に 2 回コンパイルする。本体はライブラリの Orbe に置き、ここは起動の入口を呼ぶだけにする。
    .executableTarget(
      name: "orbe-app",
      dependencies: ["Orbe"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
      name: "orbe-mcp",
      dependencies: ["OrbeControlClient", "OrbeJobCore", "OrbePaths", "OrbeProcess"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
      name: "orbe-cli",
      dependencies: ["OrbeControlClient", "OrbePaths", "OrbeSessionLog", "OrbeJobCore"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
      name: "orbe-report",
      dependencies: [
        "OrbeAgentHook", "OrbeProcess", "OrbeSessionLog", "OrbeTerminalCore", "OrbeTerminalWire",
      ],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
      name: "orbe-request",
      dependencies: [
        "OrbeAgentHook", "OrbeControlClient", "OrbePaths", "OrbeTerminalCore", "OrbeTerminalWire",
      ],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
      name: "orbe-terminal-host",
      dependencies: ["OrbePaths", "OrbeTerminalHost", "OrbeTerminalWire"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
      name: "orbe-terminal-host-launcher",
      dependencies: ["OrbeProcess"],
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
          "-Xlinker", "\(Context.packageDirectory)/app/terminal-host-launcher/Info.plist",
        ])
      ]
    ),
    .executableTarget(
      name: "orbe-sound",
      dependencies: ["OrbeSound"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
      name: "DesignTokensCatalogCore",
      path: "Tools/DesignTokensCatalogCore",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
      name: "DesignTokensCatalogGenerator",
      dependencies: ["DesignTokensCatalogCore"],
      path: "Tools/DesignTokensCatalogGenerator",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .plugin(
      name: "DesignTokensCatalogPlugin",
      capability: .buildTool(),
      dependencies: ["DesignTokensCatalogGenerator"]
    ),
    .target(
      name: "OrbeTestSupport",
      path: "Tests/OrbeTestSupport",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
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
        "Orbe", "OrbeEditorCore", "OrbeEditorEngine", "OrbeTerminalCore", "OrbeTerminalHost",
        "OrbeTerminalWire", "OrbeTestSupport", "orbe-fake-acp", "GhosttyVt",
        "DesignTokensCatalogCore", "OrbeControlClient",
        .product(name: "OrbeRemoteWire", package: "OrbeRemoteWire"),
      ],
      resources: [.copy("Fixtures")],
      swiftSettings: [.swiftLanguageMode(.v5)],
      plugins: [.plugin(name: "DesignTokensCatalogPlugin")]
    ),
    .testTarget(
      name: "OrbeReportTests",
      dependencies: ["OrbeAgentHook", "orbe-report", "OrbeTestSupport"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
  ]
)

// swift build は、配布物を差し替えても、ヘッダーの更新日時が前回のビルドより古ければ、前の配布物のモジュールを使い続ける。配布物ごとに引数を変えて、モジュールを分ける。
let artifactSettings = package.targets.filter { $0.type == .binary }.map {
  CSetting.define("\($0.name.uppercased())_ARTIFACT", to: $0.checksum ?? $0.path)
}
let typesAcceptingCSettings: [Target.TargetType] = [.regular, .executable, .test, .macro]
for target in package.targets where typesAcceptingCSettings.contains(target.type) {
  target.cSettings = (target.cSettings ?? []) + artifactSettings
}
