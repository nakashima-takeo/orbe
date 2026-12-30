import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessRepoTrustSubpaletteTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private func makeEnv() throws -> HarnessPluginsTestEnv {
    try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.hooks(in: orbe, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
      try Fixture.agent(in: orbe, "reviewer", description: "確認\u{200B}役")
      try Fixture.write(
        #"{"name": "lint"}"#, to: orbe.appendingPathComponent("plugins/lint/plugin.json"))
    }
  }

  private func controller(_ env: HarnessPluginsTestEnv) throws
    -> HarnessRepoTrustSubpaletteController
  {
    env.palette.openSubpalette(.harnessRepositoryTrust)
    return try XCTUnwrap(env.palette.activeSubpalette as? HarnessRepoTrustSubpaletteController)
  }

  func testPreviewTrustAndRevokeWithKeys() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try controller(env)
    let model = ctrl.model
    XCTAssertEqual(model.state, .untrusted)
    XCTAssertEqual(
      model.targetPath, HarnessSettingsContext.abbreviateHomePath(env.target.worktreeRoot),
      "信頼の対象になるリポジトリ全体の場所を示す")
    XCTAssertEqual(model.plugins.count, 1)
    XCTAssertEqual(model.standalone.hooks.count, 1)
    XCTAssertEqual(model.standalone.agents.count, 1)
    XCTAssertTrue(model.containsHiddenCharacters, "説明文の幅ゼロ空白を検出する")
    XCTAssertTrue(env.palette.render.customBodyFocusesCard)
    XCTAssertTrue(env.palette.render.rows.isEmpty)

    env.palette.render.onDelete()
    XCTAssertFalse(env.isTrusted, "未信頼の ⌫ は何もしない")

    env.palette.render.onActivate()
    XCTAssertTrue(env.isTrusted)
    XCTAssertTrue(ctrl.model.canRevoke)

    env.palette.render.onActivate()
    XCTAssertTrue(env.isTrusted, "信頼済みの Enter は取消しない")

    env.palette.render.onDelete()
    XCTAssertFalse(env.isTrusted)
    XCTAssertEqual(ctrl.model.state, .untrusted)

    env.palette.render.onEscape()
    XCTAssertNil(env.palette.activeSubpalette)
  }

  func testExternalTrustAndDatabaseFaultAreReflected() throws {
    let env = try makeEnv()
    let ctrl = try controller(env)
    try env.store.setRepositoryTrust(scope: env.target.scope)
    XCTAssertTrue(ctrl.model.canRevoke, "外部からの信頼付与を反映する")

    env.store.close()
    XCTAssertEqual(ctrl.model.state, .databaseUnavailable)
    XCTAssertEqual(ctrl.model.plugins.count, 1, "DB 利用不可でもプレビューは表示する")
    env.palette.render.onDelete()
    env.palette.render.onActivate()
    XCTAssertNil(ctrl.errorMessage, "DB 利用不可では書込を試みない")
  }

  func testHiddenCharacterDetectionDependsOnFieldKind() throws {
    let family = "👨‍👩‍👧"
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.write(
        #"{"name": "kit", "displayName": "\#(family) Kit", "homepage": "https://exa\u200Dmple.com"}"#,
        to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    let model = try controller(env).model
    let meta = try XCTUnwrap(model.plugins.items.first).meta
    func field(_ key: L10nKey) throws -> HarnessExtensionText {
      try XCTUnwrap(meta.first { $0.labelKey == key }).value
    }
    let displayName = try field(.settingsHarnessExtMetaDisplayName)
    let homepage = try field(.settingsHarnessExtMetaHomepage)

    XCTAssertEqual(displayName.text, "\(family) Kit")
    XCTAssertFalse(displayName.containsHiddenCharacters)
    XCTAssertEqual(homepage.text, #"https://exa\u{200D}mple.com"#)
    XCTAssertTrue(homepage.containsHiddenCharacters)
    XCTAssertTrue(model.containsHiddenCharacters)
  }

  func testSectionShowsFiftyNamesWithoutSplittingCollisionsAndScansOmittedGroups() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      for index in 0...50 {
        let description = index == 50 ? "末尾\u{200B}" : "エージェント"
        try Fixture.agent(in: orbe, String(format: "r%02d", index), description: description)
      }
      try Fixture.agent(in: orbe, "sub/r49")
    }
    defer { env.store.close() }
    let model = try controller(env).model

    let agents = model.standalone.agents
    XCTAssertEqual(agents.items.count, 51)
    XCTAssertEqual(agents.displayCount, 51)
    XCTAssertEqual(agents.omitted, 1)
    XCTAssertEqual(
      agents.items.suffix(2).map(\.location?.text), ["agents/r49.md", "agents/sub/r49.md"])
    XCTAssertTrue(model.hasTruncatedContent)
    XCTAssertTrue(model.containsHiddenCharacters, "表示しなかった 51 件目の不可視文字も警告する")
  }

  func testNestedPreviewStaysWithinRenderedLineBudget() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      for plugin in 0..<4 {
        let servers = (0..<50).map { server in
          let pairs = (0..<30).map { key in
            let hidden = plugin == 3 && server == 49 && key == 29
            return #""K\#(key)": "\#(hidden ? #"v\u200B"# : "v")""#
          }
          let variables = pairs.joined(separator: ", ")
          return #""s\#(server)": {"command": "/bin/cat", "env": {\#(variables)}}"#
        }
        try Fixture.mcp(
          in: orbe.appendingPathComponent("plugins/p\(plugin)"),
          #"{"mcpServers": {\#(servers.joined(separator: ", "))}}"#)
      }
    }
    defer { env.store.close() }
    let model = try controller(env).model

    XCTAssertEqual(model.plugins.count, 4)
    XCTAssertGreaterThan(model.plugins.omitted, 0, "予算を使い切った後のプラグインは省略する")
    let firstServer = try XCTUnwrap(model.plugins.items.first?.items?.mcpServers.items.first)
    XCTAssertEqual(firstServer.pairs.items.count, HarnessExtensionPreviewBuilder.maxPairsPerItem)
    XCTAssertEqual(firstServer.pairs.omitted, 30 - HarnessExtensionPreviewBuilder.maxPairsPerItem)
    XCTAssertLessThanOrEqual(
      Self.renderedLines(model), HarnessExtensionPreviewBuilder.maxTotalRenderedLines)
    XCTAssertTrue(model.hasTruncatedContent)
    XCTAssertTrue(model.containsHiddenCharacters, "予算を超えて表示しなかった定義の不可視文字も警告する")
  }

  func testRenderedLineBudgetKeepsGroupsWholeAndStopsAfterOverflow() {
    var builder = HarnessExtensionPreviewBuilder(maxRenderedLines: 3)
    let grouped = builder.groupedSection([["a", "b"], ["c", "d"], ["e"]]) {
      $0.text($1, .identifier).text
    }
    XCTAssertEqual(grouped.items, ["a", "b"])
    XCTAssertEqual(grouped.omitted, 2, "残り 1 行に収まらない組で予算を使い切り、後続の組も展開しない")
    let next = builder.section(["f\u{200B}"]) { $0.text($1, .identifier).text }
    XCTAssertTrue(next.items.isEmpty)
    XCTAssertEqual(next.omitted, 1)
    XCTAssertTrue(builder.hasTruncatedContent)
    XCTAssertTrue(builder.containsHiddenCharacters)
  }

  func testDiagnosticsOnlyRepositoryIsNotEmpty() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.mcp(in: orbe, #"{"foo": 1, "mcpServers": {}}"#)
    }
    defer { env.store.close() }
    let model = try controller(env).model
    XCTAssertTrue(model.standalone.isEmpty)
    XCTAssertFalse(model.standalone.diagnostics.isEmpty)
    XCTAssertFalse(model.isEmpty)
  }

  func testTheLocationOfAWorkspaceIsShownAsTrustedWithoutARevocation() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    env.store.workspaceRoots = { [env.target.folder] }
    let ctrl = try controller(env)
    XCTAssertEqual(ctrl.model.state, .trustedAsWorkspace, "記録があっても workspace の根拠を示す")
    XCTAssertFalse(ctrl.model.canTrust)
    XCTAssertFalse(ctrl.model.canRevoke)

    env.palette.render.onDelete()
    env.palette.render.onActivate()
    XCTAssertEqual(env.store.trustedRepositories().map(\.scope), [env.target.scope])
    XCTAssertNil(ctrl.errorMessage)
  }

  func testOwnTrustWriteDoesNotNotifyListeners() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    _ = try controller(env)
    let session = try XCTUnwrap(env.palette.harnessSession?.extensionSummary)
    var notified = 0
    let listener = session.addListener { _ in notified += 1 }
    defer { session.removeListener(listener) }

    env.palette.render.onActivate()
    XCTAssertTrue(env.isTrusted)
    XCTAssertEqual(notified, 0)

    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(notified, 1)
  }

  private static func renderedLines(_ model: HarnessRepositoryTrustModel) -> Int {
    func lines(_ diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>) -> Int
    {
      diagnostics.items.count
    }
    func lines(_ items: HarnessExtensionPackageItems) -> Int {
      let mcp = items.mcpServers.items.reduce(0) {
        $0 + 1 + $1.pairs.items.count + lines($1.diagnostics)
      }
      let hooks = items.hooks.items.reduce(0) { $0 + 1 + lines($1.diagnostics) }
      let documents = (items.agents.items + items.skills.items).reduce(0) {
        $0 + 1 + lines($1.diagnostics)
      }
      return mcp + hooks + documents + lines(items.diagnostics)
    }
    let plugins = model.plugins.items.reduce(0) {
      $0 + 1 + lines($1.diagnostics) + ($1.items.map(lines) ?? 0)
    }
    return plugins + lines(model.standalone) + lines(model.layerDiagnostics)
  }

  func testUntrustedSameNamePluginShowsReplacesUser() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#,
        to: Fixture.registeredFolder("kit", for: userRoot).appendingPathComponent("plugin.json"))
      try Fixture.write(
        #"{"name": "kit"}"#, to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
      try Fixture.write(
        #"{"name": "lint"}"#, to: orbe.appendingPathComponent("plugins/lint/plugin.json"))
    }
    defer { env.store.close() }
    let model = try controller(env).model
    XCTAssertEqual(model.state, .untrusted)
    let replaces = Dictionary(
      uniqueKeysWithValues: model.plugins.items.map { ($0.name.text, $0.replacesUser) })
    XCTAssertEqual(replaces, ["kit": true, "lint": false])
  }

  func testUserLayerCollisionDoesNotMarkUntrustedRepositoryPlugin() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      for name in ["alpha", "beta"] {
        try Fixture.mcp(
          in: Fixture.registeredFolder(name, for: userRoot),
          #"{"mcpServers": {"search": {"command": "\#(name)"}}}"#)
      }
      try Fixture.mcp(
        in: orbe.appendingPathComponent("plugins/remote"),
        #"{"mcpServers": {"search": {"command": "remote"}}}"#)
    }
    defer { env.store.close() }
    let model = try controller(env).model
    XCTAssertEqual(model.state, .untrusted)
    let card = try XCTUnwrap(model.plugins.items.first { $0.name.text == "remote" })
    let servers = try XCTUnwrap(card.items).mcpServers.items
    XCTAssertEqual(servers.map(\.name.text), ["search"])
    XCTAssertEqual(servers.map(\.isConflicted), [false])
  }

  func testUnresolvedTargetRejectsTrustOperations() throws {
    let env = try HarnessPluginsTestEnv.make(resolvesTarget: false)
    defer { env.store.close() }
    let ctrl = try controller(env)
    XCTAssertEqual(ctrl.model.state, .unresolved)
    XCTAssertEqual(
      env.palette.render.hint,
      env.palette.localization.string(.settingsHarnessRepoTrustHintBack))

    env.palette.render.onActivate()
    env.palette.render.onDelete()
    XCTAssertTrue(env.store.snapshot().extensions.trustedRepositories.isEmpty)
    XCTAssertNil(ctrl.errorMessage)
  }
}
