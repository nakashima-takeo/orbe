import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginsSubpaletteTests {
  func testListAndDetailCountOneNameAndIdentifyBothCollidingFiles() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, _ in
      let kit = Fixture.registeredFolder("kit", for: userRoot)
      try Fixture.agent(in: kit, "a/check")
      try Fixture.agent(in: kit, "b/check")
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    let group = try XCTUnwrap(ctrl.group(named: "kit"))
    let info = HarnessPluginDetailInfoModel(
      group: group, registered: nil, l10n: env.palette.localization)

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

  func testEnablementWriteFailureShowsReasonInTheList() throws {
    let env = try makeEnv(corruptible: true)
    defer { env.store.close() }
    let ctrl = try open(env)
    env.palette.render.onActivate()
    try select(.globalEnablement, in: ctrl, env)
    try env.corruptDatabase()

    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .list, "登録の一覧を読めないので、詳細を続けて表示しない")
    XCTAssertFalse(ctrl.listRows.contains(.plugin("alpha")))
    let banner = try XCTUnwrap(env.palette.render.rows.first)
    XCTAssertTrue(banner.failure)
    XCTAssertNotEqual(
      banner.label, env.palette.localization.string(.settingsHarnessDbUnavailable),
      "汎用の DB 利用不可ではなく書込の失敗理由を出す")
    XCTAssertEqual(ctrl.listRows.last, .register)
    XCTAssertEqual(env.palette.render.rows.last?.enabled, false, "登録を始められない")
  }

  func testEnablementWriteFailureKeepsTheDetailOfARepositoryPlugin() throws {
    let env = try HarnessPluginsTestEnv.make(corruptible: true) { _, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#, to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    env.palette.render.onActivate()
    try select(.globalEnablement, in: ctrl, env)
    try env.corruptDatabase()

    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("kit"))
    XCTAssertEqual(ctrl.detailRows.first, .errorBanner)
    XCTAssertNotEqual(
      env.palette.render.rows.first?.label,
      env.palette.localization.string(.settingsHarnessDbUnavailable),
      "汎用の DB 利用不可ではなく書込の失敗理由を出す")
    XCTAssertFalse(env.palette.render.rows.contains(where: \.enabled), "保存できない行を選ばせない")
  }

  func testNonconformingPluginDetailFocusesCardAndReturns() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.write(
        #"{"name": "MyPlugin"}"#, to: orbe.appendingPathComponent("plugins/MyPlugin/plugin.json"))
    }
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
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

  func testUpdateStartedElsewhereIsFollowedAndItsFailureRemainsInTheDetail() throws {
    let env = try HarnessPluginsTestEnv.make()
    defer { env.store.close() }
    let coordinator = env.context.pluginCoordinator
    let remote = try registerRemote("kit", env)
    let ctrl = try open(env)
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("kit"))
    try select(.update, in: ctrl, env)
    let label = env.palette.render.rows[env.palette.render.selected].label

    try remote.holdConnections()
    let connections = remote.connections
    let update = try coordinator.update("kit")
    pumpMain(until: { remote.connections > connections }, "ほかの入口からの更新の開始")
    pumpMain(
      until: { env.palette.render.rows[env.palette.render.selected].label != label }, "進捗の表示")
    try remote.releaseConnections()
    let result = try HarnessEngineTestSupport.awaitMain { try await update.value }
    pumpMain(
      until: { updateDetail(ctrl, env) == "最新（\(result.commit.prefix(7))）" }, "ほかの入口からの更新の結果")

    try remote.refuseConnections("Host key verification failed.")
    env.palette.render.onActivate()
    pumpMain(until: { ctrl.detailRows.contains(.updateFailure) }, "失敗の表示")

    XCTAssertFalse(ctrl.detailRows.contains(.errorBanner))
    let index = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .updateFailure))
    XCTAssertEqual(
      env.palette.render.rows[index].label,
      "更新の失敗: \(HarnessPluginError.unknownHostKey.message(.ja))")
    env.palette.render.onEscape()
    env.palette.render.onActivate()
    XCTAssertTrue(ctrl.detailRows.contains(.updateFailure), "詳細を開き直しても示す")
  }

  func testDetailShowsOnlyTheResultOfTheLastCheck() throws {
    let env = try HarnessPluginsTestEnv.make()
    defer { env.store.close() }
    let coordinator = env.context.pluginCoordinator
    let remote = try registerRemote("kit", env)
    try coordinator.setAutoUpdate("kit", true)
    let ctrl = try open(env)
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("kit"))
    XCTAssertNil(updateDetail(ctrl, env))
    try select(.update, in: ctrl, env)
    env.palette.render.onActivate()
    pumpMain(until: { updateDetail(ctrl, env)?.hasPrefix("最新") == true }, "手動の更新の結果")

    try remote.refuseConnections("Host key verification failed.")
    HarnessEngineTestSupport.awaitMainVoid { await coordinator.updateAutomatically() }
    pumpMain(until: { ctrl.detailRows.contains(.updateFailure) }, "自動更新の失敗")
    XCTAssertNil(updateDetail(ctrl, env), "失敗と、前の更新の結果を並べない")

    try remote.acceptConnections()
    try remote.skill("review", body: "次の本文")
    let next = remote.publish()
    HarnessEngineTestSupport.awaitMainVoid { await coordinator.updateAutomatically() }
    pumpMain(until: { !ctrl.detailRows.contains(.updateFailure) }, "自動更新の成功")
    XCTAssertEqual(updateDetail(ctrl, env), "\(next.prefix(7)) に更新")
  }

  func testDetailOfARepositoryPluginLeavesOutTheRegistrationItReplaces() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#, to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    _ = try registerRemote("kit", env)
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    let group = try XCTUnwrap(ctrl.group(named: "kit"))
    XCTAssertTrue(group.replacesUser)
    let info = HarnessPluginDetailInfoModel(
      group: group, registered: env.store.registeredPlugin("kit"), l10n: env.palette.localization)

    XCTAssertNil(info.source)
    XCTAssertEqual(info.relation?.contains("acme/kit"), true, "置き換えた登録の取得元を示す")
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("kit"))
    for row in [HarnessPluginRows.DetailRowKind.sourceHeader, .autoUpdate, .update, .unregister] {
      XCTAssertFalse(ctrl.detailRows.contains(row), "\(row)")
    }
  }

  private func registerRemote(
    _ name: String, _ env: HarnessPluginsTestEnv
  ) throws -> HarnessPluginRemoteFixture {
    let remote = try HarnessPluginRemoteFixture("acme/\(name)")
    try remote.manifest(name)
    try remote.skill("review")
    remote.publish()
    let coordinator = env.context.pluginCoordinator
    let input = try XCTUnwrap(HarnessPluginRemoteInput(remote.url))
    let progress = HarnessPluginProgress()
    _ = try HarnessEngineTestSupport.awaitMain {
      let fetched = try await coordinator.fetch(input, mode: .detached, progress: progress).value
      return try await coordinator.register(
        fetched, plugins: [], autoUpdate: false, mode: .detached, progress: progress
      ).value
    }
    return remote
  }

  func testBrokenTrustedRepositoryPluginDoesNotFallBackToUserPlugin() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#,
        to: Fixture.registeredFolder("kit", for: userRoot).appendingPathComponent("plugin.json"))
      try Fixture.write("{", to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    let group = try XCTUnwrap(ctrl.group(named: "kit"))
    XCTAssertEqual(group.primary.plugin.source, .repository)
  }
}
