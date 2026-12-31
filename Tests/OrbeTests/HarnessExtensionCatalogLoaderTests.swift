import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessExtensionCatalogLoaderTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  func testAbsentFoldersYieldEmptyCatalogWithoutCreatingDirectories() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home-missing")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertEqual(catalog.runtime.skills, [])
    XCTAssertEqual(catalog.runtime.agents, [])
    XCTAssertEqual(catalog.full.plugins, [])
    XCTAssertEqual(catalog.full.layerDiagnostics, [])
    XCTAssertFalse(catalog.full.userRuntimeIncomplete || catalog.full.repositoryRuntimeIncomplete)
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: repo.appendingPathComponent(".orbe").path))
  }

  func testFourPathsLoadIntoUnifiedPackages() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    try Fixture.skill(in: home, "u-skill")
    try Fixture.agent(in: home, "u-agent", description: "ユーザーエージェント")
    let kit = home.appendingPathComponent("plugins/kit")
    try Fixture.skill(in: kit, "k-skill")
    try Fixture.agent(in: kit, "k-agent", description: "プラグインエージェント")
    try Fixture.skill(in: orbe, "r-skill")
    let tools = orbe.appendingPathComponent("plugins/tools")
    try Fixture.write(
      #"{"name": "tools", "version": "1.0.0"}"#, to: tools.appendingPathComponent("plugin.json"))
    try Fixture.skill(in: tools, "t-skill")
    for root in [home, orbe, kit, tools] {
      try Fixture.write(
        #"{"extra":{"description":"追加定義"}}"#, to: root.appendingPathComponent("roles.json"))
    }
    for root in [home, orbe] {
      try Fixture.write(
        #"{"mcpServers": {"claude": {"command": "node"}}}"#,
        to: root.appendingPathComponent(".mcp.json"))
    }

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertEqual(
      catalog.runtime.skills.map { "\($0.name.rawValue)@\($0.source)" },
      ["kit:k-skill@user", "r-skill@repository", "tools:t-skill@repository", "u-skill@user"])
    XCTAssertEqual(catalog.runtime.agents.map(\.name.rawValue), ["kit:k-agent", "u-agent"])
    XCTAssertEqual(
      catalog.runtime.mcpServers, [],
      "プラグインに属さない .mcp.json は Claude Code 自身の設定なので読まない")
    XCTAssertNil(catalog.plugin("kit", .user)?.plugin.manifest, "plugin.json 省略時はディレクトリ名で認識する")
    XCTAssertEqual(catalog.plugin("kit", .user)?.isActive, true)
    XCTAssertEqual(catalog.plugin("tools", .repository)?.plugin.manifest?.version, "1.0.0")
    XCTAssertEqual(
      catalog.plugin("tools", .repository)?.plugin.resolvedRootPath, Fixture.canonicalPath(tools))
    XCTAssertEqual(
      catalog.runtime.resolveSkill(name: "r-skill").value?.directoryPath,
      Fixture.canonicalPath(orbe.appendingPathComponent("skills/r-skill")))
  }

  func testBrokenPluginManifestExcludesWholePluginWithoutReadingContents() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = home.appendingPathComponent("plugins/kit")
    try Fixture.write("{", to: kit.appendingPathComponent(".claude-plugin/plugin.json"))
    try Fixture.write(#"{"name": "kit"}"#, to: kit.appendingPathComponent("plugin.json"))
    try Fixture.skill(in: kit, "k-skill")
    try Fixture.agent(in: kit, "k-agent", description: "d")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let entry = catalog.plugin("kit", .user)
    XCTAssertEqual(entry?.plugin.validity, .invalid)
    XCTAssertEqual(entry?.isActive, false)
    XCTAssertNil(entry?.plugin.package, "配下の agents/・skills/ を読まない")
    XCTAssertEqual(entry?.plugin.diagnostics.map(\.code), [.invalidJSON])
    XCTAssertEqual(
      catalog.runtime.resolveSkill(name: "kit:k-skill").reason,
      "プラグイン「kit」が不正または読み込み上限で打ち切られたため、スキル「kit:k-skill」は利用できません。")
    XCTAssertNotNil(catalog.runtime.resolveAgentForStart(name: "kit:k-agent").reason)
  }

  func testAgentDocumentsExcludeInvalidAgentsAndNormalizeInstructions() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let file = home.appendingPathComponent("agents/review/check.md")
    try Fixture.write(
      "---\nname: reviewer\nmodel: sonnet\ntools: [\n  \"Read\"\n]\ndisallowedTools: [a] [b]\n"
        + "readonly: true\ndescription: 確認\n---\n  指示\r\n",
      to: file)
    try Fixture.agent(in: home, "blank", body: " \n ")
    try Fixture.agent(in: home, "Upper")
    try Fixture.write("---\n---\n", to: home.appendingPathComponent("agents/missing.md"))
    try Fixture.agent(in: home, "one/shared")
    try Fixture.write(
      "---\nname: shared\ndescription: []\n---\n",
      to: home.appendingPathComponent("agents/two/other.md"))

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
    let runtime = catalog.runtime
    XCTAssertEqual(runtime.agents.map(\.name.rawValue), ["blank", "reviewer"])
    XCTAssertEqual(runtime.resolveAgentForStart(name: "reviewer").value?.instructions, "指示")
    XCTAssertNil(runtime.resolveAgentForStart(name: "blank").value?.instructions)
    let agents = Dictionary(
      grouping: catalog.full.userStandalone.agents.map(\.agent), by: \.name.rawValue)
    XCTAssertEqual(agents["reviewer"]?.first?.filePath, Fixture.canonicalPath(file))
    XCTAssertEqual(agents["reviewer"]?.first?.relativePath, "agents/review/check.md")
    XCTAssertEqual(
      agents["reviewer"]?.first?.diagnostics.map(\.code),
      [.unenforcedRestriction(["tools", "disallowedTools", "readonly"])])
    XCTAssertEqual(agents["Upper"]?.first?.diagnostics.map(\.code), [.invalidAgentName("Upper")])
    XCTAssertEqual(
      agents["missing"]?.first?.diagnostics.map(\.code), [.missingRequiredKey("description")])
    let shared = try XCTUnwrap(agents["shared"])
    XCTAssertEqual(shared.map(\.relativePath), ["agents/one/shared.md", "agents/two/other.md"])
    for agent in shared {
      XCTAssertEqual(agent.validity, .invalid)
      XCTAssertTrue(agent.diagnostics.contains { $0.code == .agentNameCollision("shared") })
    }
    XCTAssertFalse(catalog.full.userStandalone.agentsIncomplete)
  }

  func testPluginAgentIgnoresForeignSettingsWithoutChangingTheCatalog() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = home.appendingPathComponent("plugins/kit")
    func load() -> HarnessExtensionCatalog {
      loadExtensionCatalog(userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
    }
    try Fixture.agent(in: kit, "review/check", description: "確認", body: "変更を確認します。")
    let plain = load()
    XCTAssertEqual(
      plain.runtime.resolveAgentForStart(name: "kit:check").value?.instructions, "変更を確認します。")

    try Fixture.write(
      """
      ---
      model: sonnet
      permissionMode: bypassPermissions
      hooks:
        SessionStart:
          - command: /usr/bin/true
      mcpServers: {
        docs: {command: "node", args: ["}", "]"]}
      }
      initialPrompt: |
        初回の指示
      readonly: false
      skills:
      - review
      description: 確認
      ---
      変更を確認します。
      """, to: kit.appendingPathComponent("agents/review/check.md"))

    XCTAssertEqual(load(), plain)
  }

  func testInvalidAgentsDirectoryLeavesSkillsOfSamePackage() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    try Fixture.write("invalid", to: home.appendingPathComponent("agents"))
    try Fixture.skill(in: home, "s")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertNotNil(catalog.runtime.resolveSkill(name: "s").value)
    XCTAssertTrue(catalog.full.userStandalone.agentsIncomplete)
    XCTAssertFalse(catalog.full.userStandalone.skillsIncomplete)
    XCTAssertTrue(catalog.runtime.userRuntimeIncomplete)
    XCTAssertEqual(
      catalog.full.userStandalone.diagnostics.map {
        "\($0.section.rawValue):\($0.diagnostic.code)"
      },
      ["agents:notADirectory"])
  }
}
