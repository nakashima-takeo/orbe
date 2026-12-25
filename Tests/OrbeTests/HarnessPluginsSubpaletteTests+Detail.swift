import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginsSubpaletteTests {
  func testExternalRolePriorityChangeUpdatesDetailRow() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("alpha"))

    try env.store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5")], for: "alpha:reviewer",
      scope: .global)
    let index = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .role("alpha:reviewer")))
    XCTAssertEqual(env.palette.render.rows[index].label, "alpha:reviewer  codex")
  }

  func testRightTogglesEnablementRow() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    env.palette.render.onActivate()
    try select(.globalEnablement, in: ctrl, env)

    XCTAssertTrue(env.palette.render.onRight())
    let enablement = env.store.resolvePluginEnablement(
      for: "alpha", workspaceId: env.context.workspaceId)
    XCTAssertFalse(enablement.isGloballyEnabled)
  }

  func testEnablementWriteFailureShowsReasonAndDisablesRows() throws {
    let env = try makeEnv(corruptible: true)
    defer { env.store.close() }
    let ctrl = try open(env)
    env.palette.render.onActivate()
    try select(.globalEnablement, in: ctrl, env)
    try env.corruptDatabase()

    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("alpha"))
    let banner = try XCTUnwrap(env.palette.render.rows.first)
    XCTAssertTrue(banner.failure)
    XCTAssertNotEqual(
      banner.label, env.palette.localization.string(.settingsHarnessDbUnavailable),
      "汎用の DB 利用不可ではなく書込の失敗理由を出す")
    let index = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .globalEnablement))
    XCTAssertFalse(env.palette.render.rows[index].enabled, "再読込で DB 利用不可を反映する")
  }

  func testInvalidRoleIsNotEditable() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, _ in
      let kit = userRoot.appendingPathComponent("plugins/kit")
      try Fixture.write(#"{"name": "kit"}"#, to: kit.appendingPathComponent("plugin.json"))
      try Fixture.roles(
        in: kit, #"{"reviewer": {"description": "確認"}, "Bad Name": {"description": "不正"}}"#)
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    env.palette.render.onActivate()
    let roles = ctrl.detailRows.compactMap { row -> String? in
      if case .role(let role) = row { return role }
      return nil
    }
    XCTAssertEqual(roles, ["kit:reviewer"])
  }

  func testNonconformingPluginDetailFocusesCardAndReturns() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, _ in
      try Fixture.write(
        #"{"name": "MyPlugin"}"#,
        to: userRoot.appendingPathComponent("plugins/MyPlugin/plugin.json"))
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    let listIndex = try XCTUnwrap(ctrl.listRows.firstIndex(of: .plugin("MyPlugin")))
    env.palette.render.selected = listIndex

    for leave in [env.palette.render.onLeft, { _ = env.palette.render.onEscape() }] {
      env.palette.render.onActivate()
      XCTAssertEqual(ctrl.page, .detail("MyPlugin"))
      XCTAssertTrue(env.palette.render.rows.isEmpty)
      XCTAssertTrue(env.palette.render.customBodyFocusesCard)
      XCTAssertEqual(
        env.palette.render.hint,
        env.palette.localization.string(.settingsHarnessPluginDetailHintBack))

      leave()
      XCTAssertEqual(ctrl.page, .list)
      XCTAssertEqual(env.palette.render.selected, listIndex)
    }
  }

  func testBrokenTrustedRepositoryPluginDoesNotFallBackToUserRoles() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      let user = userRoot.appendingPathComponent("plugins/kit")
      try Fixture.write(#"{"name": "kit"}"#, to: user.appendingPathComponent("plugin.json"))
      try Fixture.roles(in: user, #"{"reviewer": {"description": "確認"}}"#)
      try Fixture.write("{", to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    let group = try XCTUnwrap(ctrl.group(named: "kit"))
    XCTAssertEqual(group.primary.plugin.source, .repository)

    env.palette.render.selected = try XCTUnwrap(ctrl.listRows.firstIndex(of: .plugin("kit")))
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("kit"))
    XCTAssertFalse(
      ctrl.detailRows.contains {
        if case .role = $0 { return true }
        return false
      })
  }
}
