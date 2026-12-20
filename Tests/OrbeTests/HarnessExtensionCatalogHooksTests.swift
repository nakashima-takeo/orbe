import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `hooks.json` の 2 層合算・プラグインの順序・ハンドラ単位の隔離・起動コマンドの解決と、統一カタログを読む前の軽量判定を守る。
///
/// 壊れると何が起きるか。未信頼リポジトリのスクリプトが Orbe の権限で動く。壊れたハンドラ 1 件で同じファイルの他の
/// ハンドラまで止まる。実行権限の無いファイルを起動して失敗し続ける。フックの無い利用者でも発火のたびにカタログを読む。
final class HarnessExtensionCatalogHooksTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }
  private var orbe: URL { repo.appendingPathComponent(".orbe") }

  func testRuntimeHooksSumStandaloneLayersThenActivePluginsByName() throws {
    try Fixture.executable(at: home.appendingPathComponent("bin/start"))
    try Fixture.hooks(
      in: home,
      #"{"hooks": {"SessionStart": [{"command": "bin/start", "args": ["${PLUGIN_ROOT}/a", "x"]}]}}"#
    )
    try Fixture.hooks(in: orbe, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
    let zeta = home.appendingPathComponent("plugins/zeta")
    try Fixture.hooks(in: zeta, #"{"hooks": {"SessionStart": [{"command": "zeta-hook"}]}}"#)
    let alpha = orbe.appendingPathComponent("plugins/alpha")
    try Fixture.executable(at: alpha.appendingPathComponent("run"))
    try Fixture.hooks(
      in: alpha,
      #"{"hooks": {"SessionStart": [{"command": "${PLUGIN_ROOT}/run"}], "Stop": [{"command": "s"}]}}"#
    )

    let trusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    let homePath = Fixture.canonicalPath(home)
    let alphaPath = Fixture.canonicalPath(alpha)
    XCTAssertEqual(
      trusted.runtime.hooks(for: .sessionStart).map(\.command),
      [
        .packageRelative(resolvedPath: homePath + "/bin/start", raw: "bin/start"),
        .absolutePath("/usr/bin/true"),
        .packageRelative(resolvedPath: alphaPath + "/run", raw: "${PLUGIN_ROOT}/run"),
        .bareCommand("zeta-hook"),
      ], "ユーザー層の単発 → リポジトリ層の単発 → プラグイン名の昇順")
    let first = try XCTUnwrap(trusted.runtime.hooks(for: .sessionStart).first)
    XCTAssertEqual(first.args, [homePath + "/a", "x"])
    XCTAssertEqual(first.pluginRootPath, homePath)
    XCTAssertEqual(trusted.runtime.hooks(for: .stop).map(\.plugin), ["alpha"])

    let untrusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false))
    XCTAssertEqual(
      untrusted.runtime.hooks(for: .sessionStart).map(\.command),
      [
        .packageRelative(resolvedPath: homePath + "/bin/start", raw: "bin/start"),
        .bareCommand("zeta-hook"),
      ], "未信頼リポジトリの単発・プラグインは実行しない")
    XCTAssertEqual(untrusted.full.repositoryStandalone?.hooks.map(\.isActive), [false])

    let disabled = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true, disabled: ["zeta"]))
    XCTAssertFalse(disabled.runtime.hooks.contains { $0.plugin == "zeta" })
    XCTAssertEqual(disabled.plugin("zeta", .user)?.hookEntries.map(\.isActive), [false])
  }

  func testInvalidHandlersAreIsolatedFromValidOnes() throws {
    try Fixture.write("#!/bin/sh\n", to: home.appendingPathComponent("bin/plain"))
    try Fixture.hooks(
      in: home,
      """
      {"hooks": {
        "Stop": [
          {"command": "ok"},
          {"command": "ok", "timeout": 5},
          {"command": "bin/plain"},
          {"command": "missing/x"},
          {"command": "/a/../b"},
          {"command": "${PLUGIN_ROOT}/../x"},
          {"command": "ok", "extensions": {"vendor": 1}}
        ],
        "PreToolUse": [{"command": "ok"}],
        "SessionEnd": []
      }}
      """)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let handlers = catalog.full.userStandalone.hooks.map(\.handler)
    XCTAssertEqual(handlers.map(\.validity), [.valid] + Array(repeating: .invalid, count: 6))
    XCTAssertEqual(
      handlers.map { $0.diagnostics.map(\.code) },
      [
        [], [.unknownKey("timeout")], [.notExecutable], [.notFound], [.invalidHookCommand],
        [.symlinkEscape], [.typeMismatch(key: "extensions")],
      ])
    XCTAssertEqual(catalog.runtime.hooks.map(\.command), [.bareCommand("ok")])
    XCTAssertFalse(catalog.full.userStandalone.hooksIncomplete)
    let layerCodes = catalog.full.userStandalone.diagnostics.filter { $0.section == .hooks }
      .map(\.diagnostic.code)
    XCTAssertEqual(
      layerCodes, [.unsupportedHookEvent("PreToolUse"), .emptyValue(key: "SessionEnd")],
      "イベント名の昇順")
  }

  /// `/` の直後に結合文字が続いても `/` として分類し、裸コマンド扱いや `..` 成分の見落としを起こさない。
  func testSlashFollowedByCombiningMarkIsClassifiedByBytes() throws {
    try Fixture.hooks(
      in: home,
      #"{"hooks": {"Stop": [{"command": "../\u0301x"}, {"command": "/usr/bin/../\u0301x"}]}}"#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertTrue(catalog.runtime.hooks.isEmpty)
    let codes = catalog.full.userStandalone.hooks.map { $0.handler.diagnostics.map(\.code) }
    XCTAssertEqual(
      codes, [[.symlinkEscape], [.invalidHookCommand]],
      "相対パスは境界外への脱出として、絶対パスは `..` 成分として拒否する")
  }

  /// venv の `python` のように、リンク名で起動されることを前提とする実行ファイルがある。
  func testRelativeCommandThroughSymlinkKeepsLinkNameInBothLayers() throws {
    for root in [home, orbe] {
      try Fixture.executable(at: root.appendingPathComponent("venv/real/python3"))
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent("venv/bin"), withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        atPath: root.appendingPathComponent("venv/bin/python").path,
        withDestinationPath: "../real/python3")
      try Fixture.hooks(in: root, #"{"hooks": {"Stop": [{"command": "venv/bin/python"}]}}"#)
    }

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertEqual(
      catalog.runtime.hooks(for: .stop).map(\.command),
      [home, orbe].map {
        .packageRelative(
          resolvedPath: Fixture.canonicalPath($0) + "/venv/bin/python", raw: "venv/bin/python")
      })
  }

  /// `${PLUGIN_DATA}` は対応しないため、文字のまま渡さず定義ごと除外する。
  func testPluginDataPlaceholderExcludesHandlersAndMCPServers() throws {
    try Fixture.hooks(
      in: home,
      #"""
      {"hooks": {"Stop": [
        {"command": "ok"},
        {"command": "${PLUGIN_DATA}/run"},
        {"command": "ok", "args": ["--state-dir", "${PLUGIN_DATA}/policy"]}
      ]}}
      """#)
    try Fixture.mcp(
      in: home,
      #"""
      {"mcpServers": {
        "ok": {"command": "node"},
        "command": {"command": "${PLUGIN_DATA}/server"},
        "args": {"command": "node", "args": ["${PLUGIN_DATA}"]},
        "env": {"command": "node", "env": {"STATE": "${PLUGIN_ROOT}/${PLUGIN_DATA}"}}
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let unsupported = [HarnessExtensionDiagnosticCode.unsupportedPlaceholder("${PLUGIN_DATA}")]
    XCTAssertEqual(catalog.runtime.hooks.map(\.command), [.bareCommand("ok")])
    XCTAssertEqual(
      catalog.full.userStandalone.hooks.map { $0.handler.diagnostics.map(\.code) },
      [[], unsupported, unsupported])
    XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), ["ok"])
    let codes = Dictionary(
      uniqueKeysWithValues: catalog.full.userStandalone.mcpServers.map {
        ($0.server.name, $0.server.diagnostics.map(\.code))
      })
    for name in ["command", "args", "env"] {
      XCTAssertEqual(codes[name], unsupported, name)
    }
  }

  /// 解決成分の予算が尽きた時点で読み込みを打ち切り、手前のハンドラは残して、後続のハンドラと後続のイベントは読まない。
  func testBudgetExhaustedMidManifestKeepsEarlierHandlers() throws {
    try Fixture.executable(at: home.appendingPathComponent("bin/tool"))
    let dotComponents = 2_000
    let command = String(repeating: "./", count: dotComponents) + "bin/tool"
    let count =
      HarnessExtensionPackageReader.LayerBudget.maxResolutionSteps / (dotComponents + 2) + 1
    XCTAssertLessThanOrEqual(count, HarnessHooksManifestParser.maxHandlersPerEvent)
    let handlers = Array(repeating: "{\"command\": \"\(command)\"}", count: count)
    try Fixture.hooks(
      in: home,
      """
      {"hooks": {
        "SessionEnd": [\(handlers.joined(separator: ","))],
        "Stop": [{"command": "ok"}]
      }}
      """)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let standalone = catalog.full.userStandalone
    XCTAssertFalse(standalone.hooks.isEmpty, "予算が尽きる前のハンドラは残す")
    XCTAssertLessThan(standalone.hooks.count, count)
    XCTAssertEqual(catalog.runtime.hooks(for: .sessionEnd).count, standalone.hooks.count)
    XCTAssertTrue(catalog.runtime.hooks(for: .stop).isEmpty, "後続のイベントは読まない")
    XCTAssertTrue(standalone.hooksIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.layerReadLimitExceeded])
    XCTAssertEqual(standalone.diagnostics.first?.section, .hooks)
  }

  func testHandlersBeyondPerEventLimitAreTruncatedAsIncomplete() throws {
    let limit = HarnessHooksManifestParser.maxHandlersPerEvent
    let handlers = Array(repeating: #"{"command": "ok"}"#, count: limit + 1)
    try Fixture.hooks(in: home, "{\"hooks\": {\"Stop\": [\(handlers.joined(separator: ","))]}}")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(catalog.runtime.hooks(for: .stop).count, limit)
    XCTAssertTrue(catalog.full.userStandalone.hooksIncomplete)
    XCTAssertEqual(
      catalog.full.userStandalone.diagnostics.map(\.diagnostic.code), [.entryLimitExceeded])
  }

  func testBrokenTopLevelMarksSectionIncompleteWithoutHandlers() throws {
    try Fixture.hooks(in: home, #"{"Stop": [{"command": "ok"}]}"#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertTrue(catalog.full.userStandalone.hooksIncomplete)
    XCTAssertEqual(catalog.full.userStandalone.hooks, [])
  }

  func testPotentialHooksManifestCheckSkipsUntrustedRepositoryAndDisabledPlugins() throws {
    let check = { (policy: HarnessExtensionCatalogPolicy) in
      HarnessExtensionCatalogLoader.hasAnyPotentialHooksManifest(
        userRoot: self.home, repositoryPath: self.repo.path, policyForTarget: { _ in policy })
    }
    try Fixture.skill(in: home, "s")
    XCTAssertFalse(check(Fixture.policy(trusted: true)))

    try Fixture.hooks(in: orbe, "{}")
    XCTAssertFalse(check(Fixture.policy(trusted: false)), "未信頼リポジトリは見ない")
    XCTAssertTrue(check(Fixture.policy(trusted: true)))

    try FileManager.default.removeItem(at: orbe.appendingPathComponent("hooks.json"))
    try Fixture.hooks(in: home.appendingPathComponent("plugins/kit"), "{}")
    XCTAssertFalse(check(Fixture.policy(trusted: true, disabled: ["kit"])), "無効なプラグインは見ない")
    XCTAssertTrue(check(Fixture.policy(trusted: true)))
  }
}
