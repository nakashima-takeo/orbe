import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginsSubpaletteTests {
  private func openRegistration(
    _ env: HarnessPluginsTestEnv
  ) throws -> HarnessPluginsSubpaletteController {
    let ctrl = try open(env)
    env.palette.render.selected = try XCTUnwrap(ctrl.listRows.firstIndex(of: .register))
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .registration)
    XCTAssertTrue(env.palette.render.fieldVisible)
    return ctrl
  }

  private func type(_ text: String, _ env: HarnessPluginsTestEnv) {
    env.palette.render.query = text
    env.palette.render.onQueryChange()
  }

  func testRepositoryIsRegisteredThenUpdatedAndUnregisteredFromTheDetail() throws {
    let env = try HarnessPluginsTestEnv.make()
    defer { env.store.close() }
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    remote.publish()
    let ctrl = try openRegistration(env)

    type("http://github.com/acme/kit", env)
    env.palette.render.onActivate()
    XCTAssertEqual(env.palette.render.rows.first?.failure, true)
    type(remote.url, env)
    XCTAssertEqual(ctrl.registrationRows, [.remote, .autoUpdate, .localFolder], "入力を直すと失敗を消す")
    env.palette.render.selected = 1
    env.palette.render.onActivate()
    env.palette.render.selected = 0
    env.palette.render.onActivate()
    pumpMain(until: { ctrl.page == .list }, "登録の完了")

    XCTAssertEqual(ctrl.listRows, [.plugin("kit"), .register])
    XCTAssertEqual(env.palette.render.selected, 0, "登録したプラグインを選ぶ")
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertEqual(env.store.registeredPlugin("kit")?.gitHub?.autoUpdate, true)

    env.palette.render.onActivate()
    try select(.autoUpdate, in: ctrl, env)
    env.palette.render.onActivate()
    XCTAssertEqual(env.store.registeredPlugin("kit")?.gitHub?.autoUpdate, false)
    try remote.skill("review", body: "次の本文")
    let next = remote.publish()
    try select(.update, in: ctrl, env)
    env.palette.render.onActivate()
    pumpMain(
      until: { updateDetail(ctrl, env) == "\(next.prefix(7)) に更新" }, "更新の完了")
    XCTAssertEqual(env.store.registeredPlugin("kit")?.gitHub?.commit, next)

    try select(.unregister, in: ctrl, env)
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertEqual(ctrl.listRows, [.empty, .register])
  }

  func testMarketplaceItemsAreFilteredAndSelectedBeforeRegistration() throws {
    let env = try HarnessPluginsTestEnv.make()
    defer { env.store.close() }
    let remote = try HarnessPluginRemoteFixture()
    for name in ["sales", "legal"] { try remote.skill("draft", in: name) }
    try remote.marketplace(
      """
      {"name":"acme","plugins":[
        {"name":"gone","source":"./gone"},
        {"name":"sales","source":"./sales"},
        {"name":"legal","source":"./legal","description":"契約書"}
      ]}
      """)
    remote.publish()
    let ctrl = try openRegistration(env)
    type(remote.url, env)
    env.palette.render.onActivate()
    pumpMain(until: { ctrl.page == .selection }, "項目の一覧")

    XCTAssertEqual(
      ctrl.selectionRows, [.register, .item("sales"), .item("legal"), .item("gone")],
      "選べる項目を先に並べる")
    XCTAssertEqual(env.palette.render.rows.map(\.enabled), [false, true, true, false])
    env.palette.render.selected = 1
    env.palette.render.onActivate()
    type("gone", env)
    XCTAssertEqual(ctrl.selectionRows, [.register, .item("gone")])
    XCTAssertEqual(
      env.palette.render.rows.map(\.enabled), [false, false], "選べる項目が残らない絞り込みでは登録しない")
    type("", env)
    XCTAssertEqual(env.palette.render.rows.first?.enabled, true)
    env.palette.render.selected = 1
    env.palette.render.onActivate()
    type("契約", env)
    XCTAssertEqual(ctrl.selectionRows, [.register, .item("legal")])
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.registration.selection?.names, ["legal"])
    XCTAssertEqual(env.palette.render.selected, 1, "切り替えた項目を選んだままにする")

    env.palette.render.selected = 0
    env.palette.render.onActivate()
    pumpMain(until: { ctrl.page == .list }, "登録の完了")
    XCTAssertEqual(ctrl.listRows, [.plugin("legal"), .register])
  }

  func testFetchWaitsForItsScreenAndIsCancelledWhenTheScreenIsLeft() throws {
    let clock = ManualClock()
    let env = try HarnessPluginsTestEnv.make(gitRunner: GitRunner(clock: clock.waits))
    defer { env.store.close() }
    let remote = try HarnessPluginRemoteFixture()
    try remote.skill("review")
    remote.publish()
    let ctrl = try openRegistration(env)
    type(remote.url, env)
    try remote.holdConnections()
    env.palette.render.onActivate()
    pumpMain(until: { remote.connections == 1 }, "取得の開始")
    let waits = "画面を開いている間は、応答を待ち続ける"
    let sleeper = try XCTUnwrap(clock.awaitSleeper(until: nil), waits)
    clock.advance(by: 86_400)
    XCTAssertTrue(clock.isAsleep(sleeper), waits)

    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .list)
    pumpMain(until: { !env.context.pluginCoordinator.hasPendingWork }, "取消の完了")
    try remote.releaseConnections()
    XCTAssertEqual(env.store.registeredPlugins, [])
    XCTAssertEqual(ctrl.page, .list)
  }

  func testFailuresAppearOnTheScreenThatStartedThem() throws {
    let clock = ManualClock()
    let env = try HarnessPluginsTestEnv.make(gitRunner: GitRunner(clock: clock.waits))
    defer { env.store.close() }
    let remote = try marketplaceWithBrokenItem()
    func assertInputShows(
      _ error: HarnessPluginError, _ ctrl: HarnessPluginsSubpaletteController, line: UInt = #line
    ) {
      pumpMain(until: { ctrl.registrationRows.first == .errorBanner }, "失敗の表示", line: line)
      XCTAssertEqual(ctrl.page, .registration, line: line)
      XCTAssertEqual(env.palette.render.rows.first?.label, error.message(.ja), line: line)
      XCTAssertEqual(env.palette.render.query, remote.url, "入力を残す", line: line)
    }

    let fetching = try openRegistration(env)
    type(remote.url, env)
    try remote.refuseConnections("ERROR: Repository not found.")
    env.palette.render.onActivate()
    assertInputShows(.repositoryNotAccessible, fetching)
    try remote.acceptConnections()

    let silent = try startRegisteringAllItems(of: remote, env)
    XCTAssertTrue(
      waitUntil(10) { clock.advance(ifNextDeadlineIsAfter: GitRunner.idleTimeout) != nil },
      "選んだ項目の登録は、応答の無いサーバーを待ち続けない")
    assertInputShows(.noResponse, silent)
    try remote.releaseConnections()

    let partial = try startRegisteringAllItems(of: remote, env)
    try remote.releaseConnections()
    pumpMain(until: { partial.page == .list }, "登録の完了")
    XCTAssertEqual(partial.listRows, [.errorBanner, .plugin("sales"), .register])
    XCTAssertEqual(env.palette.render.rows.first?.label.hasPrefix("broken: "), true)
    XCTAssertEqual(env.palette.render.selected, 1, "登録したプラグインを選ぶ")
  }

  func testFailureOfARegistrationLeftRunningAppearsInTheOpenList() throws {
    let env = try HarnessPluginsTestEnv.make()
    defer { env.store.close() }
    let remote = try marketplaceWithBrokenItem()
    let ctrl = try startRegisteringAllItems(of: remote, env)

    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.listRows, [.empty, .register])
    try remote.releaseConnections()
    pumpMain(until: { ctrl.listRows.first == .errorBanner }, "失敗の表示")

    XCTAssertEqual(
      env.palette.render.rows.first?.label,
      "broken: プラグインが不正です: .claude-plugin/plugin.json を JSON として解釈できません。")
    XCTAssertEqual(ctrl.listRows, [.errorBanner, .plugin("sales"), .register])
    XCTAssertEqual(env.palette.render.selected, 2, "選んでいた行を保つ")
    XCTAssertEqual(env.palette.render.scrollEdgeRequest?.edge, .top, "失敗の見える位置へ移る")
    env.palette.render.selected = 1
    env.palette.render.onActivate()
    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.listRows, [.plugin("sales"), .register], "一度示した失敗は残さない")
  }

  func testFailureAfterClosingAppearsInTheNextListUnlessCancelled() throws {
    let env = try HarnessPluginsTestEnv.make()
    defer { env.store.close() }
    let remote = try marketplaceWithBrokenItem()

    _ = try startRegisteringAllItems(of: remote, env)
    env.palette.render.onActivate()
    env.palette.settleSubpalette()
    pumpMain(until: { !env.context.pluginCoordinator.hasPendingWork }, "取消の完了")
    try remote.releaseConnections()
    XCTAssertEqual(try open(env).listRows, [.empty, .register], "取り消した登録は示さない")

    _ = try startRegisteringAllItems(of: remote, env)
    env.palette.settleSubpalette()
    try FileManager.default.removeItem(atPath: remote.bare)
    try remote.releaseConnections()
    let coordinator = env.context.pluginCoordinator
    pumpMain(until: { !coordinator.unseenRegistrationFailures.isEmpty }, "登録の失敗")
    XCTAssertEqual(try open(env).listRows, [.errorBanner, .empty, .register])
    XCTAssertEqual(
      env.palette.render.rows.first?.label.hasPrefix("acme/kit: "), true,
      "登録全体の失敗は、リポジトリの名前で示す")
  }

  private func marketplaceWithBrokenItem() throws -> HarnessPluginRemoteFixture {
    let remote = try HarnessPluginRemoteFixture()
    try remote.skill("draft", in: "sales")
    try remote.repository.write("broken/.claude-plugin/plugin.json", "{")
    try remote.marketplace(
      """
      {"name":"acme","plugins":[
        {"name":"sales","source":"./sales"},
        {"name":"broken","source":"./broken"}
      ]}
      """)
    remote.publish()
    return remote
  }

  private func startRegisteringAllItems(
    of remote: HarnessPluginRemoteFixture, _ env: HarnessPluginsTestEnv
  ) throws -> HarnessPluginsSubpaletteController {
    let ctrl = try openRegistration(env)
    type(remote.url, env)
    env.palette.render.onActivate()
    pumpMain(until: { ctrl.page == .selection }, "項目の一覧")
    for row in [1, 2] {
      env.palette.render.selected = row
      env.palette.render.onActivate()
    }
    try remote.holdConnections()
    let connections = remote.connections
    env.palette.render.selected = 0
    env.palette.render.onActivate()
    pumpMain(until: { remote.connections > connections }, "中身の取得の開始")
    return ctrl
  }

  func testChosenLocalFolderIsRegistered() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("local-kit", isDirectory: true)
    try Fixture.skill(in: folder, "review")
    let env = try HarnessPluginsTestEnv.make(choosePluginFolder: { folder })
    defer { env.store.close() }
    let ctrl = try openRegistration(env)
    env.palette.render.selected = try XCTUnwrap(ctrl.registrationRows.firstIndex(of: .localFolder))
    env.palette.render.onActivate()
    pumpMain(until: { ctrl.page == .list }, "登録の完了")

    XCTAssertEqual(
      env.store.registeredPlugin("local-kit")?.source, .local(path: folder.path))
    env.palette.render.onActivate()
    XCTAssertEqual(
      ctrl.detailRows.suffix(2), [.sourceHeader, .unregister], "ローカルの登録に更新の操作は無い")
  }
}
