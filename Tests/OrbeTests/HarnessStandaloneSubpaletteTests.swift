import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessStandaloneSubpaletteTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private func makeEnv(corruptible: Bool = false) throws -> HarnessPluginsTestEnv {
    try HarnessPluginsTestEnv.make(corruptible: corruptible) { userRoot, orbe in
      try Fixture.roles(
        in: userRoot,
        #"""
        {"reviewer": {"description": "個人のレビュー担当"},
         "writer": {"description": "文書担当", "instructions": "簡潔に書く"}}
        """#)
      try Fixture.roles(
        in: orbe,
        #"{"reviewer": {"description": "チームのレビュー担当"}, "triage": {"description": "切り分け"}}"#)
      try Fixture.hooks(in: orbe, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
    }
  }

  private func open(_ env: HarnessPluginsTestEnv) throws -> HarnessStandaloneSubpaletteController {
    env.palette.openSubpalette(.harnessStandalone)
    return try XCTUnwrap(env.palette.activeSubpalette as? HarnessStandaloneSubpaletteController)
  }

  private func select(
    _ row: HarnessStandaloneRows.RowKind, in ctrl: HarnessStandaloneSubpaletteController,
    _ env: HarnessPluginsTestEnv
  ) throws {
    env.palette.render.selected = try XCTUnwrap(ctrl.rows.firstIndex(of: row))
  }

  func testUntrustedGuideTrustRoundTripReplacesRoleRows() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(
      ctrl.rows, [.untrustedGuide, .rolesHeader, .role("reviewer"), .role("writer")],
      "未信頼のリポジトリ層の役割は編集対象に出さない")
    XCTAssertEqual(env.palette.render.rows.first?.label, "未信頼リポジトリの単発定義（3 件）— 確認して信頼")
    XCTAssertNotNil(env.palette.render.customBody)
    XCTAssertFalse(env.palette.render.customBodyFocusesCard)
    XCTAssertFalse(env.palette.render.fieldVisible)
    XCTAssertEqual(env.palette.render.selected, 0)

    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .repositoryTrust)
    env.palette.render.onActivate()
    XCTAssertTrue(env.store.isRepositoryTrusted(scope: env.target.scope))

    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertEqual(ctrl.rows, [.rolesHeader, .role("reviewer"), .role("triage"), .role("writer")])
    let index = try XCTUnwrap(ctrl.rows.firstIndex(of: .role("reviewer")))
    XCTAssertEqual(env.palette.render.selected, index, "誘導が消えたら先頭の役割を選ぶ")
    XCTAssertEqual(env.palette.render.rows[index].label, "reviewer  全体順を継承")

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

  func testRolePriorityEditAndReturnReflectsSummary() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    try select(.role("writer"), in: ctrl, env)
    XCTAssertTrue(env.palette.render.onRight())
    XCTAssertEqual(ctrl.page, .rolePriority("writer"))
    XCTAssertEqual(env.palette.render.breadcrumb, "‹ writer")
    XCTAssertTrue(env.palette.render.onTab())
    XCTAssertEqual(ctrl.rolePriority?.scope, .workspace)

    try env.store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5")], for: "writer", scope: .global)
    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertNil(ctrl.rolePriority)
    let index = try XCTUnwrap(ctrl.rows.firstIndex(of: .role("writer")))
    XCTAssertEqual(env.palette.render.selected, index, "戻り先は編集した役割の行")
    XCTAssertEqual(env.palette.render.rows[index].label, "writer  codex")
  }

  func testExternalRoleOverrideRemovalClosesPicker() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    _ = env.store.addChangeObserver { [signals = env.context.policySignals] _ in signals.bump() }
    let ctrl = try open(env)
    try select(.role("writer"), in: ctrl, env)
    XCTAssertTrue(env.palette.render.onRight())
    XCTAssertTrue(env.palette.render.onTab())
    let page = try XCTUnwrap(ctrl.rolePriority)
    env.palette.render.selected = try XCTUnwrap(page.rows.firstIndex(of: .createOverride))
    env.palette.render.onActivate()
    env.palette.render.selected = try XCTUnwrap(page.rows.firstIndex(of: .add))
    env.palette.render.onActivate()
    env.palette.render.query = "codex"
    env.palette.render.onQueryChange()
    XCTAssertTrue(page.isPickerOpen, "前提: ピッカーを開いている")
    let focusToken = env.palette.render.focusToken

    try env.store.removeRoleFallbackPriority(
      for: "writer", scope: .workspace(env.context.workspaceId))
    XCTAssertTrue(waitUntil { !env.palette.render.fieldVisible }, "ピッカーを閉じる")
    XCTAssertFalse(page.isPickerOpen)
    XCTAssertEqual(ctrl.page, .rolePriority("writer"), "役割の優先順の面に留まる")
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertGreaterThan(env.palette.render.focusToken, focusToken, "入力欄から一覧へ焦点を戻す")
    XCTAssertEqual(
      env.palette.render.selected, page.rows.firstIndex(of: .createOverride),
      "上書きが無くなったので `この workspace で上書き` を選ぶ")
  }

  func testRevokedTrustWhileEditingFallsBackToOverview() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    try select(.role("reviewer"), in: ctrl, env)
    env.palette.render.onActivate()
    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(ctrl.page, .rolePriority("reviewer"), "ユーザー層の reviewer が実行対象になる")

    try env.store.setRepositoryTrust(scope: env.target.scope)
    env.palette.render.onEscape()
    try select(.role("triage"), in: ctrl, env)
    env.palette.render.onActivate()
    XCTAssertNotNil(ctrl.rolePriority)

    let focusToken = env.palette.render.focusToken
    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertNil(ctrl.rolePriority)
    XCTAssertNotEqual(env.palette.render.focusToken, focusToken, "戻した面へ焦点を置き直す")
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertFalse(ctrl.rows.contains(.role("triage")))
    XCTAssertEqual(ctrl.rows.first, .untrustedGuide)
    XCTAssertEqual(env.palette.render.selected, 0, "消えた役割の代わりに先頭の選択可能行を選ぶ")
  }

  func testDatabaseFaultWhileEditingFallsBackWithBanner() throws {
    let env = try makeEnv(corruptible: true)
    defer { env.store.close() }
    try env.store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5")], for: "writer", scope: .global)
    let ctrl = try open(env)
    try select(.role("writer"), in: ctrl, env)
    env.palette.render.onActivate()
    env.palette.render.selected = try XCTUnwrap(
      ctrl.rolePriority?.rows.firstIndex(of: .candidate(0)))

    try env.corruptDatabase()
    env.palette.render.onDelete()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertEqual(ctrl.rows.first, .errorBanner)
    let banner = try XCTUnwrap(env.palette.render.rows.first)
    XCTAssertTrue(banner.failure)
    XCTAssertNotEqual(
      banner.label, env.palette.localization.string(.settingsHarnessDbUnavailable),
      "汎用の DB 利用不可ではなく書込の失敗理由を出す")
    XCTAssertFalse(ctrl.rows.contains(.untrustedGuide), "DB 利用不可では信頼の誘導を出さない")
    let index = try XCTUnwrap(ctrl.rows.firstIndex(of: .role("writer")))
    XCTAssertFalse(env.palette.render.rows[index].enabled)
  }

  func testInvalidRolesOnlyShowUnavailableNote() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, _ in
      try Fixture.roles(in: userRoot, #"{"Bad Name": {"description": "不正な名前"}}"#)
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.rows, [.rolesHeader, .noRoles])
    XCTAssertEqual(env.palette.render.hint, "←/esc 戻る")
  }
}
