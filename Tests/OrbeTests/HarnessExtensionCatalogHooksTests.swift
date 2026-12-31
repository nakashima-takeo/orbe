import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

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
    let alpha = Fixture.registeredFolder("alpha", for: home)
    try Fixture.write("{}", to: alpha.appendingPathComponent(".claude-plugin/plugin.json"))
    try Fixture.hooks(in: alpha, #"{"hooks": {"SessionStart": [{"command": "alpha-hook"}]}}"#)
    let zeta = orbe.appendingPathComponent("plugins/zeta")
    try Fixture.executable(at: zeta.appendingPathComponent("run"))
    try Fixture.hooks(
      in: zeta,
      #"{"hooks": {"SessionStart": [{"command": "${PLUGIN_ROOT}/run"}], "Stop": [{"command": "s"}]}}"#
    )

    let trusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    let homePath = Fixture.canonicalPath(home)
    let zetaPath = Fixture.canonicalPath(zeta)
    XCTAssertEqual(
      trusted.runtime.hooks(for: .sessionStart).map(\.command),
      [
        .packageRelative(resolvedPath: homePath + "/bin/start", raw: "bin/start"),
        .absolutePath("/usr/bin/true"),
        .bareCommand("alpha-hook"),
        .packageRelative(resolvedPath: zetaPath + "/run", raw: "${PLUGIN_ROOT}/run"),
      ], "ユーザー層の単発 → リポジトリ層の単発 → プラグイン名の昇順")
    let first = try XCTUnwrap(trusted.runtime.hooks(for: .sessionStart).first)
    XCTAssertEqual(first.args, [homePath + "/a", "x"])
    XCTAssertEqual(first.pluginRootPath, homePath)
    XCTAssertEqual(trusted.runtime.hooks(for: .stop).map(\.plugin), ["zeta"])

    let untrusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false))
    XCTAssertEqual(
      untrusted.runtime.hooks(for: .sessionStart).map(\.command),
      [
        .packageRelative(resolvedPath: homePath + "/bin/start", raw: "bin/start"),
        .bareCommand("alpha-hook"),
      ], "未信頼リポジトリの単発・プラグインは実行しない")
    XCTAssertEqual(untrusted.full.repositoryStandalone?.hooks.map(\.isActive), [false])

    let disabled = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true, disabled: ["alpha"]))
    XCTAssertFalse(disabled.runtime.hooks.contains { $0.plugin == "alpha" })
    XCTAssertEqual(disabled.plugin("alpha", .user)?.hookEntries.map(\.isActive), [false])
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

  func testBudgetExhaustedMidManifestKeepsMCPAndEarlierHandlers() throws {
    try Fixture.mcp(in: home, #"{"mcpServers":{"docs":{"command":"node"}}}"#)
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
    XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), ["docs"])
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
    for kit in [
      Fixture.registeredFolder("kit", for: home), orbe.appendingPathComponent("plugins/kit"),
    ] {
      try Fixture.hooks(in: kit, "{}")
      XCTAssertFalse(
        check(Fixture.policy(trusted: true, disabled: ["kit"], registeredFor: home)),
        "無効なプラグインは見ない: \(kit.path)")
      XCTAssertTrue(check(Fixture.policy(trusted: true, registeredFor: home)), kit.path)
      try FileManager.default.removeItem(at: kit)
    }
  }
}
