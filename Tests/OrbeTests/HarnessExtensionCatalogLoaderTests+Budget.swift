import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  func testInspectionOnlyPluginsUseSeparateBudgetFromRuntimeTargets() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    try Fixture.budgetExhaustingSkills(in: home.appendingPathComponent("plugins/a-disabled"))
    try Fixture.skill(in: home.appendingPathComponent("plugins/b-disabled"), "b")
    try Fixture.skill(in: home.appendingPathComponent("plugins/kit"), "a")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil,
      policy: Fixture.policy(trusted: false, disabled: ["a-disabled", "b-disabled"]))

    XCTAssertNotNil(catalog.runtime.resolveSkill(name: "kit:a").value)
    XCTAssertFalse(catalog.full.userRuntimeIncomplete)
    XCTAssertTrue(catalog.full.userInspectionIncomplete)
    XCTAssertEqual(catalog.plugin("a-disabled", .user)?.plugin.package?.skillsIncomplete, true)
    XCTAssertEqual(
      catalog.plugin("b-disabled", .user)?.plugin.diagnostics.map(\.code),
      [.layerReadLimitExceeded], "読込バイト数の予算が尽きた後のプラグインは打切りとして計上する")
  }

  func testResolutionStepBudgetCutsRepositoryLayerWithoutFallingBackToUserPlugin() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    try Fixture.write("指示", to: orbe.appendingPathComponent("real.md"))
    try FileManager.default.createSymbolicLink(
      atPath: orbe.appendingPathComponent("deep.md").path,
      withDestinationPath: dotPrefixedPath("real.md", dots: 500))
    try Fixture.roles(in: orbe, rolesManifest(instructionsFile: "deep.md", count: 140))
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/kit"), "a")
    try Fixture.skill(in: home.appendingPathComponent("plugins/kit"), "a")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertTrue(catalog.runtime.repositoryRuntimeIncomplete, "打切りをリポジトリ層の不完全として伝える")
    XCTAssertFalse(catalog.runtime.userRuntimeIncomplete, "リポジトリ層の打切りをユーザー層の不完全にしない")
    let standalone = try XCTUnwrap(catalog.full.repositoryStandalone)
    XCTAssertTrue(standalone.rolesIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.layerReadLimitExceeded])
    XCTAssertEqual(catalog.runtime.resolveRoleForStart(name: "r000").value?.instructions, "指示")
    XCTAssertEqual(
      catalog.runtime.resolveRoleForStart(name: "r139").reason,
      "役割「r139」はリポジトリ層の読み込みが不完全なため利用できません。")
    XCTAssertEqual(
      catalog.plugin("kit", .repository)?.plugin.diagnostics.map(\.code), [.layerReadLimitExceeded])
    XCTAssertEqual(
      catalog.runtime.resolveSkill(name: "kit:a").reason,
      "リポジトリ層のプラグイン「kit」が不正または読み込み上限で打ち切られたため、スキル「kit:a」は利用できません"
        + "（ユーザー層の同名プラグインへは切り替えません）。")
  }

  private func dotPrefixedPath(_ file: String, dots: Int) -> String {
    String(repeating: "./", count: dots) + file
  }

  private func rolesManifest(instructionsFile: String, count: Int) -> String {
    let entries = (0..<count).map {
      String(
        format: #""r%03d": {"description": "d", "instructionsFile": "%@"}"#, $0, instructionsFile)
    }
    return "{" + entries.joined(separator: ",") + "}"
  }
}
