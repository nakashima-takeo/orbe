import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「プラグイン」サブパレットの詳細画面——有効設定の切替と書込失敗、役割の露出条件、上段の行が無い詳細での
/// キー操作、外部からの優先順変更の反映を守る。
extension HarnessPluginsSubpaletteTests {
  /// 詳細の表示中に別画面で優先順が変わったら、役割行の要約を即時に更新する。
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

  /// 有効設定の行は `→` でも反転する。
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

  /// 有効化の書込で DB の破損が分かったら、書込の失敗理由をバナーに出し、有効設定の行を押せなくする。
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

  /// 定義エラーの役割は優先順の編集対象に出さない。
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

  /// 規約外の名前のディレクトリは上段の行が無い詳細になり、カードがキーを受けて `←` / `Esc` で一覧へ戻れる。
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

  /// 信頼済みリポジトリのプラグインが壊れていても、同名の正常なユーザー層へフォールバックせず、役割を編集対象に出さない
  /// （実行時もユーザー層を使わない）。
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
