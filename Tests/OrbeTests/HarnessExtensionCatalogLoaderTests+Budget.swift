import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 層予算（64 MiB）の打切りでリポジトリ層プラグインがユーザー層へ切り替わらないことと、設定確認用だけが読む対象の
/// 予算が実行対象の予算・不完全フラグへ干渉しないことを守る。
extension HarnessExtensionCatalogLoaderTests {
  func testRepositoryPluginCutOffByLayerBudgetDoesNotFallBackToUserPlugin() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    try Fixture.budgetExhaustingSkills(in: orbe)
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/kit"), "a")
    try Fixture.skill(in: home.appendingPathComponent("plugins/kit"), "a")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertTrue(catalog.runtime.repositoryRuntimeIncomplete)
    XCTAssertFalse(catalog.runtime.userRuntimeIncomplete)
    XCTAssertTrue(catalog.runtime.resolveSkill(name: "kit:a").reason?.contains("切り替えません") == true)
    let repositoryKit = catalog.plugin("kit", .repository)
    XCTAssertEqual(repositoryKit?.plugin.validity, .invalid)
    XCTAssertEqual(repositoryKit?.plugin.diagnostics.map(\.code), [.layerReadLimitExceeded])
    XCTAssertEqual(catalog.plugin("kit", .user)?.overrideStatus, .overriddenByRepository)
    XCTAssertEqual(catalog.plugin("kit", .user)?.isActive, false)
  }

  func testInspectionOnlyPluginsUseSeparateBudgetFromRuntimeTargets() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    // 名前順で実行対象より先に来る無効プラグインが予算を使い切っても、実行対象の読込は打ち切られない。
    try Fixture.budgetExhaustingSkills(in: home.appendingPathComponent("plugins/a-disabled"))
    try Fixture.skill(in: home.appendingPathComponent("plugins/kit"), "a")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil,
      policy: Fixture.policy(trusted: false, disabled: ["a-disabled"]))

    XCTAssertNotNil(catalog.runtime.resolveSkill(name: "kit:a").value)
    XCTAssertFalse(catalog.full.userRuntimeIncomplete)
    XCTAssertTrue(catalog.full.userInspectionIncomplete)
    XCTAssertEqual(catalog.plugin("a-disabled", .user)?.plugin.package?.skillsIncomplete, true)
  }
}
