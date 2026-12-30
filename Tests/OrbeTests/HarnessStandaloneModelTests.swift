import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessStandaloneModelTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private struct Layers {
    let userRoot: URL
    let repo: URL
    var orbe: URL { repo.appendingPathComponent(".orbe", isDirectory: true) }
  }

  private func makeLayers() throws -> Layers {
    let base = TestScratch.caseDir.appendingPathComponent(
      "standalone-\(UUID().uuidString)", isDirectory: true)
    let layers = Layers(
      userRoot: base.appendingPathComponent("home", isDirectory: true),
      repo: base.appendingPathComponent("repo", isDirectory: true))
    try FileManager.default.createDirectory(
      at: layers.repo.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: layers.userRoot, withIntermediateDirectories: true)
    return layers
  }

  private func makeModel(_ layers: Layers, trusted: Bool) throws -> HarnessStandaloneModel {
    let catalog = loadExtensionCatalog(
      userRoot: layers.userRoot, repository: layers.repo, policy: Fixture.policy(trusted: trusted))
    return HarnessStandaloneModel(
      view: catalog.full, config: .emptyAvailable,
      target: try XCTUnwrap(HarnessRepositoryTarget.resolve(path: layers.repo.path)),
      l10n: LocalizationStore(language: .ja))
  }

  private func badges(_ item: HarnessExtensionDocumentItem) -> [String] {
    item.badges.map(\.text)
  }

  func testTrustedLayersOrderByCompositionAndKeepUserOnBrokenRepository() throws {
    let layers = try makeLayers()
    let kit = Fixture.registeredFolder("kit", for: layers.userRoot)
    try Fixture.write(#"{"name": "kit"}"#, to: kit.appendingPathComponent("plugin.json"))
    try Fixture.mcp(in: kit, #"{"mcpServers": {"docs": {"command": "/bin/cat"}}}"#)
    try Fixture.agent(in: layers.userRoot, "reviewer", description: "個人")
    try Fixture.agent(in: layers.userRoot, "writer", description: "文")
    try Fixture.mcp(
      in: layers.userRoot, #"{"mcpServers": {"docs": {"command": "/bin/echo"}}}"#)
    try Fixture.hooks(
      in: layers.userRoot, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
    try Fixture.agent(in: layers.orbe, "reviewer", description: "チーム")
    try Fixture.mcp(in: layers.orbe, #"{"mcpServers": {"docs": "broken"}}"#)
    try Fixture.hooks(
      in: layers.orbe, #"{"hooks": {"SessionStart": [{"command": "/bin/sh"}]}}"#)

    let model = try makeModel(layers, trusted: true)
    let agents = model.items.agents
    XCTAssertEqual(agents.items.map(\.description?.text), ["チーム", "個人", "文"])
    XCTAssertEqual(agents.items.map(badges), [["リポジトリ（上書き中）"], ["ユーザー（上書きにより無効）"], ["ユーザー"]])
    XCTAssertEqual(agents.items.map(\.isInactive), [false, true, false])
    XCTAssertEqual(agents.items.first?.badges.first?.tone, .success)
    XCTAssertEqual(agents.displayCount, 2, "同名の 2 層定義は 1 件と数える")
    XCTAssertEqual(model.counts.agents, 2)

    let mcp = model.items.mcpServers.items
    XCTAssertEqual(mcp.map(\.validity), [.valid, .invalid], "破損したリポジトリ層より有効なユーザー層を先に並べる")
    XCTAssertEqual(mcp.map(\.isConflicted), [true, false])
    XCTAssertEqual(mcp.map { $0.badges.map(\.text) }, [["ユーザー"], ["リポジトリ"]])
    XCTAssertEqual(mcp.last?.badges.first?.tone, .plain, "破損した定義に成功の色を付けない")
    XCTAssertEqual(mcp.map(\.isInactive), [true, true], "プラグインと衝突したユーザー層も接続しないため減光する")

    let hooks = model.items.hooks.items
    XCTAssertEqual(hooks.map { $0.badges.map(\.text) }, [["ユーザー"], ["リポジトリ"]])
    XCTAssertEqual(model.counts.hooks, 2, "フックは 2 層を合算して数える")
    XCTAssertNotNil(model.items.hooksNote)
  }

  func testCollidingOverridingMCPServerIsDimmed() throws {
    let layers = try makeLayers()
    let kit = Fixture.registeredFolder("kit", for: layers.userRoot)
    try Fixture.write(#"{"name": "kit"}"#, to: kit.appendingPathComponent("plugin.json"))
    try Fixture.mcp(in: kit, #"{"mcpServers": {"github": {"command": "/bin/cat"}}}"#)
    try Fixture.mcp(
      in: layers.userRoot, #"{"mcpServers": {"github": {"command": "/bin/echo"}}}"#)
    try Fixture.mcp(in: layers.orbe, #"{"mcpServers": {"github": {"command": "/bin/sh"}}}"#)

    let mcp = try makeModel(layers, trusted: true).items.mcpServers.items
    XCTAssertEqual(
      mcp.map { $0.badges.map(\.text) }, [["リポジトリ（上書き中）"], ["ユーザー（上書きにより無効）"]])
    XCTAssertEqual(mcp.map(\.isConflicted), [true, false])
    XCTAssertEqual(mcp.map(\.isInactive), [true, true])
  }

  func testTrustedRepositoryOnlyBrokenDefinitionsAreNotShownAsActive() throws {
    let layers = try makeLayers()
    try Fixture.agent(in: layers.orbe, "Bad Name", description: "不正な名前")
    try Fixture.hooks(
      in: layers.orbe,
      #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}, {"command": "/a/../b"}]}}"#)

    let model = try makeModel(layers, trusted: true)
    let agent = try XCTUnwrap(model.items.agents.items.first)
    XCTAssertEqual(agent.badges, [HarnessExtensionBadge(text: "リポジトリ", tone: .plain)])
    XCTAssertTrue(agent.isInactive)
    let hooks = model.items.hooks.items
    XCTAssertEqual(hooks.map(\.badges.first?.tone), [.success, .plain])
    XCTAssertEqual(hooks.map(\.isInactive), [false, true])
  }

  func testUntrustedRepositoryIsInactiveAndMarksUserCandidate() throws {
    let layers = try makeLayers()
    try Fixture.agent(in: layers.userRoot, "reviewer", description: "個人")
    try Fixture.agent(in: layers.orbe, "reviewer", description: "チーム")
    try Fixture.skill(in: layers.orbe, "summarize")

    let model = try makeModel(layers, trusted: false)
    let agents = model.items.agents.items
    XCTAssertEqual(agents.map(\.description?.text), ["個人", "チーム"])
    XCTAssertEqual(
      agents.map(badges), [["ユーザー", "未信頼候補あり"], ["リポジトリ · 未信頼のため無効"]])
    XCTAssertEqual(agents.map(\.isInactive), [false, true])
    XCTAssertEqual(model.items.skills.items.map(badges), [["リポジトリ · 未信頼のため無効"]])
    XCTAssertEqual(model.items.skills.items.first?.isInactive, true)
    XCTAssertEqual(model.repositoryState, .untrusted)
  }

  func testGroupedLimitKeepsAllCollidingFilesWithTheirEffectiveUserDefinition() throws {
    let layers = try makeLayers()
    for index in 0...50 {
      let description = index == 50 ? "末尾\u{200B}" : "エージェント"
      try Fixture.agent(
        in: layers.userRoot, String(format: "r%02d", index), description: description)
    }
    try Fixture.agent(in: layers.orbe, "a/r49")
    try Fixture.agent(in: layers.orbe, "b/r49")

    let model = try makeModel(layers, trusted: true)
    let agents = model.items.agents
    XCTAssertEqual(agents.items.count, 52)
    XCTAssertEqual(
      agents.items.suffix(3).map(\.location?.text),
      ["agents/r49.md", "agents/a/r49.md", "agents/b/r49.md"])
    XCTAssertEqual(agents.items.suffix(3).map(\.isInactive), [false, true, true])
    XCTAssertEqual(agents.omitted, 1)
    XCTAssertEqual(agents.displayCount, 51)
    XCTAssertTrue(model.hasTruncatedContent)
    XCTAssertTrue(model.containsHiddenCharacters, "表示しなかった組の不可視文字も警告する")
  }

  func testSummaryStandaloneAttentionExcludesPluginOnlyIssues() throws {
    let layers = try makeLayers()
    try Fixture.write(
      "{",
      to: Fixture.registeredFolder("broken", for: layers.userRoot).appendingPathComponent(
        "plugin.json"))
    let l10n = LocalizationStore(language: .ja)
    let policy = Fixture.policy(trusted: false)

    let load = {
      HarnessExtensionSummary(
        catalog: self.loadExtensionCatalog(
          userRoot: layers.userRoot, repository: layers.repo, policy: policy))
    }
    var summary = load()
    XCTAssertTrue(summary.hasPluginAttention)
    XCTAssertFalse(summary.hasStandaloneAttention)
    XCTAssertNil(summary.standaloneDetail(l10n: l10n))

    try Fixture.agent(in: layers.userRoot, "writer", description: "文書")
    try Fixture.agent(in: layers.userRoot, "Bad Name", description: "x")
    summary = load()
    XCTAssertEqual(summary.standaloneCount, 2)
    XCTAssertEqual(summary.standaloneDetail(l10n: l10n), "2 件 · 要確認")
  }

  func testSummaryRequestsReviewForUnlaunchableServersButNotForNotes() throws {
    let layers = try makeLayers()
    func summary(server: String) throws -> HarnessExtensionSummary {
      let plugins = [
        "user": Fixture.registeredFolder("user-kit", for: layers.userRoot),
        "repo": layers.orbe.appendingPathComponent("plugins/repo-kit"),
      ]
      for (layer, root) in ["user": layers.userRoot, "repo": layers.orbe] {
        let plugin = try XCTUnwrap(plugins[layer])
        try Fixture.write("x", to: plugin.appendingPathComponent("commands/run.md"))
        for (name, folder) in ["\(layer)-solo": root, "\(layer)-kit": plugin] {
          try Fixture.mcp(in: folder, "{\"mcpServers\": {\"\(name)\": \(server)}}")
        }
      }
      return HarnessExtensionSummary(
        catalog: loadExtensionCatalog(
          userRoot: layers.userRoot, repository: layers.repo, policy: Fixture.policy(trusted: true))
      )
    }

    let noted = try summary(server: #"{"command": "node", "disabled": true}"#)
    XCTAssertEqual(noted.pluginCount, 2)
    XCTAssertFalse(noted.hasPluginAttention)
    XCTAssertFalse(noted.hasStandaloneAttention)
    XCTAssertFalse(noted.repositoryNeedsReview)

    let unlaunchable = try summary(server: #"{"command": "node", "cwd": "/tmp"}"#)
    XCTAssertTrue(unlaunchable.hasPluginAttention)
    XCTAssertTrue(unlaunchable.hasStandaloneAttention)
    XCTAssertTrue(unlaunchable.repositoryNeedsReview)
  }

  func testSummaryPluginOnlyCollisionDoesNotMarkStandalone() throws {
    let layers = try makeLayers()
    for name in ["alpha", "beta"] {
      let plugin = Fixture.registeredFolder(name, for: layers.userRoot)
      try Fixture.write(#"{"name": "\#(name)"}"#, to: plugin.appendingPathComponent("plugin.json"))
      try Fixture.mcp(in: plugin, #"{"mcpServers": {"search": {"command": "/bin/cat"}}}"#)
    }
    let summary = HarnessExtensionSummary(
      catalog: loadExtensionCatalog(
        userRoot: layers.userRoot, repository: layers.repo, policy: Fixture.policy(trusted: false)))
    XCTAssertTrue(summary.hasPluginAttention)
    XCTAssertFalse(summary.hasStandaloneAttention)
  }

  func testSummaryStandaloneCollisionWithPluginMarksStandalone() throws {
    let layers = try makeLayers()
    try Fixture.mcp(
      in: layers.userRoot, #"{"mcpServers": {"search": {"command": "/bin/echo"}}}"#)
    let load = {
      HarnessExtensionSummary(
        catalog: self.loadExtensionCatalog(
          userRoot: layers.userRoot, repository: layers.repo, policy: Fixture.policy(trusted: false)
        ))
    }
    XCTAssertFalse(load().hasStandaloneAttention)

    let kit = Fixture.registeredFolder("kit", for: layers.userRoot)
    try Fixture.write(#"{"name": "kit"}"#, to: kit.appendingPathComponent("plugin.json"))
    try Fixture.mcp(in: kit, #"{"mcpServers": {"search": {"command": "/bin/cat"}}}"#)
    XCTAssertTrue(load().hasStandaloneAttention)
  }

  func testSummaryStandaloneOnlyBreakageDoesNotMarkPlugins() throws {
    let layers = try makeLayers()
    try Fixture.write("invalid", to: layers.userRoot.appendingPathComponent("agents/invalid.md"))
    let summary = HarnessExtensionSummary(
      catalog: loadExtensionCatalog(
        userRoot: layers.userRoot, repository: layers.repo, policy: Fixture.policy(trusted: false)))
    XCTAssertTrue(summary.hasStandaloneAttention)
    XCTAssertFalse(summary.hasPluginAttention)
    XCTAssertNil(summary.pluginsDetail(l10n: LocalizationStore(language: .ja)))
  }
}
