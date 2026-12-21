import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「ローカル単発」の 2 層投影（並び・補助ピル・減光・論理件数・組単位の表示上限）と、root 要約の単発判定を守る。
///
/// 壊れると何が起きるか: 破損したリポジトリ層の定義が実行中のように見える、上書きの関係が読めない、
/// 同名の組が表示上限で分断されて見出しの件数と食い違う、プラグインだけの不具合で単発に要確認が付く。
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

  /// 信頼済みのリポジトリ層の有効な定義は上書きして先に並び、破損した定義はユーザー層を残して後ろに並ぶ
  /// （ユーザー層がプラグインと衝突していても並びは変わらない）。フックは上書きせず、ユーザー層 → リポジトリ層の順に合算する。
  func testTrustedLayersOrderByCompositionAndKeepUserOnBrokenRepository() throws {
    let layers = try makeLayers()
    let kit = layers.userRoot.appendingPathComponent("plugins/kit")
    try Fixture.write(#"{"name": "kit"}"#, to: kit.appendingPathComponent("plugin.json"))
    try Fixture.mcp(in: kit, #"{"mcpServers": {"docs": {"command": "/bin/cat"}}}"#)
    try Fixture.roles(
      in: layers.userRoot, #"{"reviewer": {"description": "個人"}, "writer": {"description": "文"}}"#)
    try Fixture.mcp(
      in: layers.userRoot, #"{"mcpServers": {"docs": {"command": "/bin/echo"}}}"#)
    try Fixture.hooks(
      in: layers.userRoot, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
    try Fixture.roles(in: layers.orbe, #"{"reviewer": {"description": "チーム"}}"#)
    try Fixture.mcp(in: layers.orbe, #"{"mcpServers": {"docs": "broken"}}"#)
    try Fixture.hooks(
      in: layers.orbe, #"{"hooks": {"SessionStart": [{"command": "/bin/sh"}]}}"#)

    let model = try makeModel(layers, trusted: true)
    let roles = model.items.roles
    XCTAssertEqual(roles.items.map(\.description?.text), ["チーム", "個人", "文"])
    XCTAssertEqual(roles.items.map(badges), [["リポジトリ（上書き中）"], ["ユーザー（上書きにより無効）"], ["ユーザー"]])
    XCTAssertEqual(roles.items.map(\.isInactive), [false, true, false])
    XCTAssertEqual(roles.items.first?.badges.first?.tone, .success)
    XCTAssertEqual(roles.displayCount, 2, "同名の 2 層定義は 1 件と数える")
    XCTAssertEqual(model.counts.roles, 2)

    let mcp = model.items.mcpServers.items
    XCTAssertEqual(mcp.map(\.isInvalid), [false, true], "破損したリポジトリ層より有効なユーザー層を先に並べる")
    XCTAssertEqual(mcp.map(\.isConflicted), [true, false])
    XCTAssertEqual(mcp.map { $0.badges.map(\.text) }, [["ユーザー"], ["リポジトリ"]])
    XCTAssertEqual(mcp.last?.badges.first?.tone, .plain, "破損した定義に成功の色を付けない")
    XCTAssertEqual(mcp.map(\.isInactive), [true, true], "プラグインと衝突したユーザー層も接続しないため減光する")

    let hooks = model.items.hooks.items
    XCTAssertEqual(hooks.map { $0.badges.map(\.text) }, [["ユーザー"], ["リポジトリ"]])
    XCTAssertEqual(model.counts.hooks, 2, "フックは 2 層を合算して数える")
    XCTAssertNotNil(model.items.hooksNote)
  }

  /// 上書き中のリポジトリ層の MCP サーバーも、有効なプラグインと同名で衝突すれば接続しないため減光する。
  func testCollidingOverridingMCPServerIsDimmed() throws {
    let layers = try makeLayers()
    let kit = layers.userRoot.appendingPathComponent("plugins/kit")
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

  /// 信頼済みのリポジトリ層だけにある定義・フックは、破損していれば成功の色を付けず減光する。
  func testTrustedRepositoryOnlyBrokenDefinitionsAreNotShownAsActive() throws {
    let layers = try makeLayers()
    try Fixture.roles(in: layers.orbe, #"{"Bad Name": {"description": "不正な名前"}}"#)
    try Fixture.hooks(
      in: layers.orbe,
      #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}, {"command": "/a/../b"}]}}"#)

    let model = try makeModel(layers, trusted: true)
    let role = try XCTUnwrap(model.items.roles.items.first)
    XCTAssertEqual(role.badges, [HarnessExtensionBadge(text: "リポジトリ", tone: .plain)])
    XCTAssertTrue(role.isInactive)
    let hooks = model.items.hooks.items
    XCTAssertEqual(hooks.map(\.badges.first?.tone), [.success, .plain])
    XCTAssertEqual(hooks.map(\.isInactive), [false, true])
  }

  /// 未信頼のリポジトリ層は同名でもユーザー層を先に並べ、両方に未信頼の関係を示して無効として減光する。
  func testUntrustedRepositoryIsInactiveAndMarksUserCandidate() throws {
    let layers = try makeLayers()
    try Fixture.roles(in: layers.userRoot, #"{"reviewer": {"description": "個人"}}"#)
    try Fixture.roles(in: layers.orbe, #"{"reviewer": {"description": "チーム"}}"#)
    try Fixture.skill(in: layers.orbe, "summarize")

    let model = try makeModel(layers, trusted: false)
    let roles = model.items.roles.items
    XCTAssertEqual(roles.map(\.description?.text), ["個人", "チーム"])
    XCTAssertEqual(
      roles.map(badges), [["ユーザー", "未信頼候補あり"], ["リポジトリ · 未信頼のため無効"]])
    XCTAssertEqual(roles.map(\.isInactive), [false, true])
    XCTAssertEqual(model.items.skills.items.map(badges), [["リポジトリ · 未信頼のため無効"]])
    XCTAssertEqual(model.items.skills.items.first?.isInactive, true)
    XCTAssertEqual(model.repositoryState, .untrusted)
  }

  /// 表示上限は同名の組単位で数え、組を分断しない。表示しなかった組も不可視文字を走査する。
  func testGroupedLimitKeepsPairsTogetherAndScansOmittedGroups() throws {
    let layers = try makeLayers()
    let userRoles = (0...50).map { index in
      let description = index == 50 ? #"末尾\u200B"# : "役割"
      return String(format: #""r%02d": {"description": "%@"}"#, index, description)
    }
    try Fixture.roles(in: layers.userRoot, "{" + userRoles.joined(separator: ", ") + "}")
    try Fixture.roles(in: layers.orbe, #"{"r49": {"description": "上書き"}}"#)

    let model = try makeModel(layers, trusted: true)
    let roles = model.items.roles
    XCTAssertEqual(roles.items.count, 51, "50 組目の同名の組を分断せず 2 件とも表示する")
    XCTAssertEqual(roles.items.suffix(2).map(\.name.text), ["r49", "r49"])
    XCTAssertEqual(roles.omitted, 1)
    XCTAssertEqual(roles.displayCount, 51)
    XCTAssertTrue(model.hasTruncatedContent)
    XCTAssertTrue(model.containsHiddenCharacters, "表示しなかった組の不可視文字も警告する")
  }

  /// root の単発要約はプラグインだけの不具合を要確認に含めず、単発の定義エラーだけを要確認にする。
  func testSummaryStandaloneAttentionExcludesPluginOnlyIssues() throws {
    let layers = try makeLayers()
    try Fixture.write("{", to: layers.userRoot.appendingPathComponent("plugins/broken/plugin.json"))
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

    try Fixture.roles(
      in: layers.userRoot, #"{"writer": {"description": "文書"}, "Bad Name": {"description": "x"}}"#)
    summary = load()
    XCTAssertEqual(summary.standaloneCount, 2)
    XCTAssertEqual(summary.standaloneDetail(l10n: l10n), "2 件 · 要確認")
  }

  /// 有効なプラグインどうしの MCP サーバー名の衝突はプラグインだけの要確認にし、単発の要確認に含めない。
  func testSummaryPluginOnlyCollisionDoesNotMarkStandalone() throws {
    let layers = try makeLayers()
    for name in ["alpha", "beta"] {
      let plugin = layers.userRoot.appendingPathComponent("plugins/\(name)")
      try Fixture.write(#"{"name": "\#(name)"}"#, to: plugin.appendingPathComponent("plugin.json"))
      try Fixture.mcp(in: plugin, #"{"mcpServers": {"search": {"command": "/bin/cat"}}}"#)
    }
    let summary = HarnessExtensionSummary(
      catalog: loadExtensionCatalog(
        userRoot: layers.userRoot, repository: layers.repo, policy: Fixture.policy(trusted: false)))
    XCTAssertTrue(summary.hasPluginAttention)
    XCTAssertFalse(summary.hasStandaloneAttention)
  }

  /// 単発の MCP サーバーが有効なプラグインと同名で衝突したら、単発の要確認にする。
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

    let kit = layers.userRoot.appendingPathComponent("plugins/kit")
    try Fixture.write(#"{"name": "kit"}"#, to: kit.appendingPathComponent("plugin.json"))
    try Fixture.mcp(in: kit, #"{"mcpServers": {"search": {"command": "/bin/cat"}}}"#)
    XCTAssertTrue(load().hasStandaloneAttention)
  }

  /// 単発の `roles.json` だけが壊れていても、root「プラグイン」に要確認を付けない。
  func testSummaryStandaloneOnlyBreakageDoesNotMarkPlugins() throws {
    let layers = try makeLayers()
    try Fixture.roles(in: layers.userRoot, "{")
    let summary = HarnessExtensionSummary(
      catalog: loadExtensionCatalog(
        userRoot: layers.userRoot, repository: layers.repo, policy: Fixture.policy(trusted: false)))
    XCTAssertTrue(summary.hasStandaloneAttention)
    XCTAssertFalse(summary.hasPluginAttention)
    XCTAssertNil(summary.pluginsDetail(l10n: LocalizationStore(language: .ja)))
  }
}
