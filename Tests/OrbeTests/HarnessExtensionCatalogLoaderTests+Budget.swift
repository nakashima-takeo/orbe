import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  func testInspectionOnlyPluginsUseSeparateBudgetFromRuntimeTargets() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    try Fixture.budgetExhaustingSkills(in: Fixture.registeredFolder("a-disabled", for: home))
    try Fixture.skill(in: Fixture.registeredFolder("b-disabled", for: home), "b")
    try Fixture.skill(in: Fixture.registeredFolder("kit", for: home), "a")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil,
      policy: .available(
        isRepositoryTrusted: false,
        registeredPlugins: ["kit", "b-disabled", "a-disabled"].map {
          HarnessRegisteredPluginLocation(
            id: $0, folder: Fixture.registeredFolder($0, for: home).path)
        },
        disabledPlugins: ["a-disabled", "b-disabled"]))

    XCTAssertNotNil(catalog.runtime.resolveSkill(name: "kit:a").value)
    XCTAssertFalse(catalog.full.userRuntimeIncomplete)
    XCTAssertTrue(catalog.full.userInspectionIncomplete)
    XCTAssertEqual(catalog.plugin("a-disabled", .user)?.plugin.package?.skillsIncomplete, true)
    XCTAssertEqual(
      catalog.plugin("b-disabled", .user)?.plugin.diagnostics.map(\.code),
      [.layerReadLimitExceeded], "登録した順ではなく名前の昇順で読み、予算が尽きた後のプラグインは打切りとして扱う")
  }

  func testResolutionStepBudgetCutsRepositoryLayerWithoutFallingBackToUserPlugin() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    try Fixture.write("---\ndescription: d\n---\n指示", to: orbe.appendingPathComponent("real.md"))
    let agents = orbe.appendingPathComponent("agents")
    try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
    for index in 0..<140 {
      try FileManager.default.createSymbolicLink(
        atPath: agents.appendingPathComponent(String(format: "r%03d.md", index)).path,
        withDestinationPath: dotPrefixedPath("../real.md", dots: 500))
    }
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/kit"), "a")
    try Fixture.skill(in: Fixture.registeredFolder("kit", for: home), "a")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertTrue(catalog.runtime.repositoryRuntimeIncomplete, "打切りをリポジトリ層の不完全として伝える")
    XCTAssertFalse(catalog.runtime.userRuntimeIncomplete, "リポジトリ層の打切りをユーザー層の不完全にしない")
    let standalone = try XCTUnwrap(catalog.full.repositoryStandalone)
    XCTAssertTrue(standalone.agentsIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.layerReadLimitExceeded])
    XCTAssertEqual(catalog.runtime.resolveAgentForStart(name: "r000").value?.instructions, "指示")
    XCTAssertEqual(
      catalog.runtime.resolveAgentForStart(name: "r139").reason,
      "エージェント「r139」はリポジトリ層の読み込みが不完全なため利用できません。")
    XCTAssertEqual(
      catalog.plugin("kit", .repository)?.plugin.diagnostics.map(\.code), [.layerReadLimitExceeded])
    XCTAssertEqual(
      catalog.runtime.resolveSkill(name: "kit:a").reason,
      "リポジトリ層のプラグイン「kit」が不正または読み込み上限で打ち切られたため、スキル「kit:a」は利用できません"
        + "（ユーザー層の同名プラグインへは切り替えません）。")
  }

  func testAgentSubfoldersWithoutDocumentsConsumeTheLayerBudget() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    try Fixture.executable(at: home.appendingPathComponent("bin/tool"))
    let command = "${PLUGIN_ROOT}/" + dotPrefixedPath("bin/tool", dots: 1_978)
    let steps = HarnessExtensionPackageReader.LayerBudget.maxResolutionSteps
    let (serverCount, remainder) = steps.quotientAndRemainder(dividingBy: 1_980)
    let servers = (0..<serverCount).map { "\"s\($0)\": {\"command\": \"\(command)\"}" }
    try Fixture.mcp(in: home, "{\"mcpServers\": {\(servers.joined(separator: ","))}}")
    for index in 0...remainder {
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent("agents/d\(index)"), withIntermediateDirectories: true)
    }

    let standalone = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false)
    ).full.userStandalone

    XCTAssertFalse(standalone.mcpIncomplete, "agents/ の走査より前には予算が尽きない")
    XCTAssertTrue(standalone.agentsIncomplete)
    XCTAssertEqual(
      standalone.diagnostics.map { "\($0.section):\($0.diagnostic.code)" },
      ["agents:layerReadLimitExceeded"])
  }

  private func dotPrefixedPath(_ file: String, dots: Int) -> String {
    String(repeating: "./", count: dots) + file
  }
}
