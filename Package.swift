// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Orbe",
  platforms: [.macOS("15.7")],
  dependencies: [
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
      url:
        "https://github.com/nakashima-takeo/ghostty/releases/download/ghosttykit-dd71464e9fe12aecd65c2237849f2766347bb382/GhosttyKit.zip",
      checksum: "7f6aa8a20ca38da912a5996682203f7296c850c729b7083c3e6d2af963392b78"
    ),
    .target(
      name: "OrbePaths",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
      name: "OrbeControlClient",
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
        .linkedLibrary("iconv"),
        .linkedLibrary("stdc++"),
        .linkedLibrary("z"),
      ]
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
      dependencies: ["OrbeControlClient", "OrbeProcess", "OrbeSessionLog"],
      swiftSettings: [.swiftLanguageMode(.v5)]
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
        "Orbe", "OrbeEditorCore", "OrbeEditorEngine", "OrbeTestSupport", "orbe-fake-acp",
        "DesignTokensCatalogCore",
      ],
      swiftSettings: [.swiftLanguageMode(.v5)],
      plugins: [.plugin(name: "DesignTokensCatalogPlugin")]
    ),
    .testTarget(
      name: "OrbeReportTests",
      dependencies: ["orbe-report", "OrbeTestSupport"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
  ]
)
