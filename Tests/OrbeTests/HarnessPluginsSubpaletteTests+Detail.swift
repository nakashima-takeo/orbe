import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginsSubpaletteTests {
  func testListAndDetailCountOneNameAndIdentifyBothCollidingFiles() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, _ in
      let kit = userRoot.appendingPathComponent("plugins/kit")
      try Fixture.agent(in: kit, "a/check")
      try Fixture.agent(in: kit, "b/check")
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    let group = try XCTUnwrap(ctrl.group(named: "kit"))
    let info = HarnessPluginDetailInfoModel(
      group: group, view: ctrl.catalog.full, l10n: env.palette.localization)

    XCTAssertEqual(env.palette.render.rows.first?.label, "kit  有効 · エージェント 1")
    let agents = try XCTUnwrap(info.items?.agents)
    XCTAssertEqual(agents.displayCount, 1)
    XCTAssertEqual(
      agents.items.map(\.location?.text), ["agents/a/check.md", "agents/b/check.md"])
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

  func testBrokenTrustedRepositoryPluginDoesNotFallBackToUserPlugin() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#, to: userRoot.appendingPathComponent("plugins/kit/plugin.json"))
      try Fixture.write("{", to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    let group = try XCTUnwrap(ctrl.group(named: "kit"))
    XCTAssertEqual(group.primary.plugin.source, .repository)
  }
}
