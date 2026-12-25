import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessPluginsSubpaletteTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  func makeEnv(corruptible: Bool = false) throws -> HarnessPluginsTestEnv {
    try HarnessPluginsTestEnv.make(corruptible: corruptible) { userRoot, _ in
      let alpha = userRoot.appendingPathComponent("plugins/alpha")
      try Fixture.write(
        #"{"name": "alpha", "displayName": "Alpha Kit", "keywords": ["lint"]}"#,
        to: alpha.appendingPathComponent("plugin.json"))
      try Fixture.roles(in: alpha, #"{"reviewer": {"description": "レビュー担当"}}"#)
      try Fixture.write(
        #"{"name": "beta"}"#,
        to: userRoot.appendingPathComponent("plugins/beta/plugin.json"))
    }
  }

  func open(_ env: HarnessPluginsTestEnv) throws -> HarnessPluginsSubpaletteController {
    env.palette.openSubpalette(.harnessPlugins)
    return try XCTUnwrap(env.palette.activeSubpalette as? HarnessPluginsSubpaletteController)
  }

  func select(
    _ row: HarnessPluginRows.DetailRowKind, in ctrl: HarnessPluginsSubpaletteController,
    _ env: HarnessPluginsTestEnv
  ) throws {
    env.palette.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: row))
  }

  func testListFilterDetailNavigationAndQueryIsolation() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.listRows, [.plugin("alpha"), .plugin("beta")])
    XCTAssertTrue(env.palette.render.fieldVisible)

    env.palette.render.query = "lint"
    env.palette.render.onQueryChange()
    XCTAssertEqual(ctrl.listRows, [.plugin("alpha")])

    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("alpha"))
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertFalse(env.palette.render.fieldVisible)
    XCTAssertNotNil(env.palette.render.customBody, "下段にプラグイン情報を出す")

    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertEqual(ctrl.listRows, [.plugin("alpha"), .plugin("beta")])
    XCTAssertEqual(env.palette.render.selected, 0, "戻り先は元のプラグイン行")

    env.palette.render.selected = 1
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("beta"))
    env.palette.render.onEscape()
    XCTAssertEqual(env.palette.render.selected, 1, "先頭でない行から入っても元の行へ戻る")

    env.palette.render.onLeft()
    XCTAssertNil(env.palette.activeSubpalette)
  }

  func testEnablementTogglesHideRolesAndClearWorkspaceOverride() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    let workspaceId = env.context.workspaceId
    env.palette.render.onActivate()
    XCTAssertTrue(ctrl.detailRows.contains(.role("alpha:reviewer")))

    try select(.globalEnablement, in: ctrl, env)
    env.palette.render.onActivate()
    var enablement = env.store.resolvePluginEnablement(for: "alpha", workspaceId: workspaceId)
    XCTAssertFalse(enablement.isGloballyEnabled)
    XCTAssertFalse(ctrl.detailRows.contains(.role("alpha:reviewer")), "無効化中は役割を編集させない")
    XCTAssertTrue(ctrl.detailRows.contains(.rolesHidden))
    XCTAssertEqual(
      env.palette.render.selected, ctrl.detailRows.firstIndex(of: .globalEnablement),
      "切替後も選択行を保つ")

    try select(.workspaceEnablement, in: ctrl, env)
    env.palette.render.onActivate()
    enablement = env.store.resolvePluginEnablement(for: "alpha", workspaceId: workspaceId)
    XCTAssertEqual(enablement.workspaceOverride, true)
    XCTAssertTrue(enablement.isEnabled)
    XCTAssertTrue(ctrl.detailRows.contains(.role("alpha:reviewer")))

    env.palette.render.onDelete()
    enablement = env.store.resolvePluginEnablement(for: "alpha", workspaceId: workspaceId)
    XCTAssertNil(enablement.workspaceOverride, "⌫ で workspace の上書きを解除する")
    XCTAssertFalse(enablement.isEnabled)
  }

  func testRolePriorityScopeAndSafeReturn() throws {
    let env = try makeEnv(corruptible: true)
    defer { env.store.close() }
    try env.store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5")], for: "alpha:reviewer",
      scope: .global)
    let ctrl = try open(env)
    env.palette.render.onActivate()
    try select(.role("alpha:reviewer"), in: ctrl, env)
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .rolePriority(plugin: "alpha", role: "alpha:reviewer"))
    XCTAssertEqual(ctrl.rolePriority?.scope, .global)
    XCTAssertEqual(
      env.palette.render.caption,
      env.palette.localization.string(.settingsHarnessRolePriorityCaption))
    XCTAssertEqual(env.palette.render.segments.map(\.active), [true, false])

    XCTAssertTrue(env.palette.render.onTab())
    XCTAssertEqual(ctrl.rolePriority?.scope, .workspace)

    let focusToken = env.palette.render.focusToken
    try env.store.setPluginEnabled(false, for: "alpha", scope: .global)
    XCTAssertEqual(ctrl.page, .detail("alpha"), "外部から無効化されたら詳細へ戻る")
    XCTAssertNotEqual(env.palette.render.focusToken, focusToken, "戻した面へ焦点を置き直す")
    XCTAssertNil(ctrl.rolePriority)

    try env.store.setPluginEnabled(true, for: "alpha", scope: .global)
    try select(.role("alpha:reviewer"), in: ctrl, env)
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.rolePriority?.scope, .global)
    env.palette.render.selected = try XCTUnwrap(
      ctrl.rolePriority?.rows.firstIndex(of: .candidate(0)))
    try env.corruptDatabase()
    env.palette.render.onDelete()
    XCTAssertEqual(ctrl.page, .detail("alpha"), "DB 破損で編集面から戻る")
    let banner = try XCTUnwrap(env.palette.render.rows.first)
    XCTAssertTrue(banner.failure)
    XCTAssertNotEqual(
      banner.label, env.palette.localization.string(.settingsHarnessDbUnavailable),
      "汎用の DB 利用不可ではなく書込の失敗理由を出す")
  }

  func testRolePriorityChangeIsReflectedInDetailRow() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    env.palette.render.onActivate()
    try select(.role("alpha:reviewer"), in: ctrl, env)
    env.palette.render.onActivate()
    try env.store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5")], for: "alpha:reviewer",
      scope: .global)

    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .detail("alpha"))
    let index = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .role("alpha:reviewer")))
    XCTAssertEqual(env.palette.render.rows[index].label, "alpha:reviewer  codex")
    XCTAssertEqual(env.palette.render.selected, index, "戻り先は編集した役割の行")
  }

  func testRemovedPluginWhileEditingReturnsToListWithoutPickerQuery() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    env.palette.render.onActivate()
    try select(.role("alpha:reviewer"), in: ctrl, env)
    env.palette.render.onActivate()
    env.palette.render.selected = try XCTUnwrap(ctrl.rolePriority?.rows.firstIndex(of: .add))
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.rolePriority?.isPickerOpen, true)
    env.palette.render.query = "opus"
    env.palette.render.onQueryChange()

    try FileManager.default.removeItem(at: env.userPlugin("alpha"))
    try env.store.setPluginEnabled(false, for: "beta", scope: .global)
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertNil(ctrl.rolePriority)
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertEqual(ctrl.listRows, [.plugin("beta")])
  }

  func testRevokedRepositoryTrustHidesRolesAndLeavesEditor() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      let kit = orbe.appendingPathComponent("plugins/kit")
      try Fixture.write(#"{"name": "kit"}"#, to: kit.appendingPathComponent("plugin.json"))
      try Fixture.roles(in: kit, #"{"reviewer": {"description": "確認"}}"#)
    }
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    env.palette.render.onActivate()
    try select(.role("kit:reviewer"), in: ctrl, env)
    env.palette.render.onActivate()
    XCTAssertNotNil(ctrl.rolePriority)

    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(ctrl.page, .detail("kit"))
    XCTAssertNil(ctrl.rolePriority)
    XCTAssertFalse(ctrl.detailRows.contains(.role("kit:reviewer")))
    XCTAssertTrue(ctrl.detailRows.contains(.untrustedGuide))
  }

  func testBrokenPluginDetailIsDistinguishedFromEmptyPlugin() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, _ in
      try Fixture.write(
        #"{"name": "other"}"#, to: userRoot.appendingPathComponent("plugins/broken/plugin.json"))
      try Fixture.write(
        #"{"name": "empty"}"#, to: userRoot.appendingPathComponent("plugins/empty/plugin.json"))
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    let l10n = env.palette.localization
    func info(_ name: String) throws -> HarnessPluginDetailInfoModel {
      HarnessPluginDetailInfoModel(
        group: try XCTUnwrap(ctrl.group(named: name)), view: ctrl.catalog.full, l10n: l10n)
    }

    let broken = try info("broken")
    XCTAssertNil(broken.items, "同梱要素を読み込めなかった")
    XCTAssertFalse(broken.diagnostics.isEmpty)
    XCTAssertEqual(try info("empty").items?.isEmpty, true)
  }

  func testUntrustedCandidateGuideAndTrustRoundTrip() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#, to: userRoot.appendingPathComponent("plugins/kit/plugin.json"))
      try Fixture.write(
        #"{"name": "kit"}"#, to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.listRows, [.untrustedGuide, .plugin("kit")])
    var group = try XCTUnwrap(ctrl.group(named: "kit"))
    XCTAssertEqual(group.primary.plugin.source, .user)
    XCTAssertTrue(group.hasUntrustedRepository)

    env.palette.render.selected = 1
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.detailRows.first, .untrustedGuide)
    env.palette.render.selected = 0
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .repositoryTrust(.detail("kit")))

    env.palette.render.onActivate()
    XCTAssertTrue(env.store.isRepositoryTrusted(scope: env.target.scope))
    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .detail("kit"))
    XCTAssertFalse(ctrl.detailRows.contains(.untrustedGuide))
    group = try XCTUnwrap(ctrl.group(named: "kit"))
    XCTAssertEqual(group.primary.plugin.source, .repository)
    XCTAssertTrue(group.replacesUser)
  }
}
