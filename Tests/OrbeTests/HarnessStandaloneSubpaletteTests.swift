import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessStandaloneSubpaletteTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private func makeEnv(corruptible: Bool = false) throws -> HarnessPluginsTestEnv {
    try HarnessPluginsTestEnv.make(corruptible: corruptible) { userRoot, orbe in
      try ExtensionCatalogFixture.agent(in: userRoot, "reviewer", description: "個人のレビュー担当")
      try ExtensionCatalogFixture.agent(in: userRoot, "writer", description: "文書担当", body: "簡潔に書く")
      try Fixture.agent(in: orbe, "reviewer", description: "チームのレビュー担当")
      try Fixture.agent(in: orbe, "triage", description: "切り分け")
      try Fixture.hooks(in: orbe, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
    }
  }

  private func open(_ env: HarnessPluginsTestEnv) throws -> HarnessStandaloneSubpaletteController {
    env.palette.openSubpalette(.harnessStandalone)
    return try XCTUnwrap(env.palette.activeSubpalette as? HarnessStandaloneSubpaletteController)
  }

  func testUntrustedGuideTrustRoundTripRemovesGuide() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let orbe = URL(fileURLWithPath: env.target.worktreeRoot).appendingPathComponent(".orbe")
    try Fixture.agent(in: orbe, "sub/triage")
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.rows, [.untrustedGuide])
    XCTAssertEqual(env.palette.render.rows.first?.label, "未信頼リポジトリの単発定義（3 件）— 確認して信頼")
    XCTAssertNotNil(env.palette.render.customBody)
    XCTAssertFalse(env.palette.render.customBodyFocusesCard)
    XCTAssertFalse(env.palette.render.fieldVisible)
    XCTAssertEqual(env.palette.render.selected, 0)

    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .repositoryTrust)
    env.palette.render.onActivate()
    XCTAssertTrue(env.isTrusted)

    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertEqual(ctrl.rows, [])
    XCTAssertTrue(env.palette.render.customBodyFocusesCard, "行が無ければ定義の一覧へ焦点を置く")
    XCTAssertEqual(env.palette.render.hint, "←/esc 戻る")

    env.palette.render.onLeft()
    XCTAssertNil(env.palette.activeSubpalette)
  }

  func testEmptyStandaloneFocusesCardAndReturnsWithLeft() throws {
    let env = try HarnessPluginsTestEnv.make()
    defer { env.store.close() }
    _ = try open(env)
    XCTAssertTrue(env.palette.render.rows.isEmpty)
    XCTAssertTrue(env.palette.render.customBodyFocusesCard)
    XCTAssertEqual(env.palette.render.hint, "←/esc 戻る")

    env.palette.render.onLeft()
    XCTAssertNil(env.palette.activeSubpalette)
  }

  func testRevokedTrustRestoresGuide() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.rows, [])

    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertEqual(ctrl.rows, [.untrustedGuide])
    XCTAssertFalse(env.palette.render.customBodyFocusesCard)
  }

  func testDatabaseFaultReplacesGuideWithBanner() throws {
    let env = try makeEnv(corruptible: true)
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.rows, [.untrustedGuide])

    try env.corruptDatabase()
    XCTAssertThrowsError(try env.store.setRepositoryTrust(scope: env.target.scope))
    XCTAssertEqual(ctrl.rows, [.errorBanner], "DB 利用不可では信頼の誘導を出さない")
    XCTAssertEqual(env.palette.render.rows.first?.failure, true)
    XCTAssertEqual(env.palette.render.hint, "←/esc 戻る")
  }
}
