import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessPluginsSubpaletteTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  func makeEnv(corruptible: Bool = false) throws -> HarnessPluginsTestEnv {
    try HarnessPluginsTestEnv.make(corruptible: corruptible) { userRoot, _ in
      let alpha = Fixture.registeredFolder("alpha", for: userRoot)
      try Fixture.write(
        #"{"name": "alpha", "displayName": "Alpha Kit", "keywords": ["lint"]}"#,
        to: alpha.appendingPathComponent("plugin.json"))
      try Fixture.write(
        #"{"name": "beta"}"#,
        to: Fixture.registeredFolder("beta", for: userRoot).appendingPathComponent("plugin.json"))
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

  func updateDetail(
    _ ctrl: HarnessPluginsSubpaletteController, _ env: HarnessPluginsTestEnv
  ) -> String? {
    ctrl.detailRows.firstIndex(of: .update).flatMap { env.palette.render.rows[$0].detail }
  }

  func testListFilterDetailNavigationAndQueryIsolation() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.listRows, [.plugin("alpha"), .plugin("beta"), .register])
    XCTAssertTrue(env.palette.render.fieldVisible)

    env.palette.render.query = "lint"
    env.palette.render.onQueryChange()
    XCTAssertEqual(ctrl.listRows, [.plugin("alpha"), .register])

    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("alpha"))
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertFalse(env.palette.render.fieldVisible)
    XCTAssertNotNil(env.palette.render.customBody, "下段にプラグイン情報を出す")

    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertEqual(ctrl.listRows, [.plugin("alpha"), .plugin("beta"), .register])
    XCTAssertEqual(env.palette.render.selected, 0, "戻り先は元のプラグイン行")

    env.palette.render.selected = 1
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("beta"))
    env.palette.render.onEscape()
    XCTAssertEqual(env.palette.render.selected, 1, "先頭でない行から入っても元の行へ戻る")

    env.palette.render.onLeft()
    XCTAssertNil(env.palette.activeSubpalette)
  }

  func testEnablementTogglesKeepSelectionAndClearWorkspaceOverride() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    let workspaceId = env.context.workspaceId
    env.palette.render.onActivate()
    try select(.globalEnablement, in: ctrl, env)
    env.palette.render.onActivate()
    var enablement = env.store.resolvePluginEnablement(for: "alpha", workspaceId: workspaceId)
    XCTAssertFalse(enablement.isGloballyEnabled)
    XCTAssertEqual(
      env.palette.render.selected, ctrl.detailRows.firstIndex(of: .globalEnablement),
      "切替後も選択行を保つ")

    try select(.workspaceEnablement, in: ctrl, env)
    env.palette.render.onActivate()
    enablement = env.store.resolvePluginEnablement(for: "alpha", workspaceId: workspaceId)
    XCTAssertEqual(enablement.workspaceOverride, true)
    XCTAssertTrue(enablement.isEnabled)

    env.palette.render.onDelete()
    enablement = env.store.resolvePluginEnablement(for: "alpha", workspaceId: workspaceId)
    XCTAssertNil(enablement.workspaceOverride, "⌫ で workspace の上書きを解除する")
    XCTAssertFalse(enablement.isEnabled)
  }

  func testRemovedPluginReturnsFromDetailToList() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .detail("alpha"))
    let focusToken = env.palette.render.focusToken

    XCTAssertTrue(try env.store.removeRegisteredPlugin("alpha"))
    XCTAssertEqual(ctrl.page, .list)
    XCTAssertNotEqual(env.palette.render.focusToken, focusToken, "戻した面へ焦点を置き直す")
    XCTAssertEqual(ctrl.listRows, [.plugin("beta"), .register])
  }

  func testRevokedRepositoryTrustShowsGuideInDetail() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#, to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    env.palette.render.onActivate()
    XCTAssertFalse(ctrl.detailRows.contains(.untrustedGuide))

    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(ctrl.page, .detail("kit"))
    XCTAssertTrue(ctrl.detailRows.contains(.untrustedGuide))
  }

  func testDetailDistinguishesBrokenEmptyAndPartlySupportedPlugins() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, _ in
      try Fixture.write(
        "{",
        to: Fixture.registeredFolder("broken", for: userRoot).appendingPathComponent("plugin.json"))
      try Fixture.write(
        #"{"name": "empty"}"#,
        to: Fixture.registeredFolder("empty", for: userRoot).appendingPathComponent("plugin.json"))
      let partial = Fixture.registeredFolder("partial", for: userRoot)
      try Fixture.skill(in: partial, "own")
      try Fixture.write("x", to: partial.appendingPathComponent("commands/run.md"))
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    let l10n = env.palette.localization
    func info(_ name: String) throws -> HarnessPluginDetailInfoModel {
      HarnessPluginDetailInfoModel(
        group: try XCTUnwrap(ctrl.group(named: name)), registered: nil, l10n: l10n)
    }

    let broken = try info("broken")
    XCTAssertNil(broken.items, "同梱要素を読み込めなかった")
    XCTAssertFalse(broken.diagnostics.isEmpty)
    XCTAssertEqual(try info("empty").items?.isEmpty, true)
    XCTAssertTrue(try info("empty").notes.isEmpty)
    let partial = try info("partial")
    XCTAssertEqual(partial.items?.skills.count, 1)
    XCTAssertEqual(partial.notes.items.map(\.severity), [.note])
    XCTAssertTrue(
      partial.diagnostics.isEmpty, "Orbe が対応していない要素は、確認を求める診断に含めない")
  }

  func testUntrustedCandidateGuideAndTrustRoundTrip() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#,
        to: Fixture.registeredFolder("kit", for: userRoot).appendingPathComponent("plugin.json"))
      try Fixture.write(
        #"{"name": "kit"}"#, to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.listRows, [.untrustedGuide, .plugin("kit"), .register])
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
    XCTAssertTrue(env.isTrusted)
    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .detail("kit"))
    XCTAssertFalse(ctrl.detailRows.contains(.untrustedGuide))
    group = try XCTUnwrap(ctrl.group(named: "kit"))
    XCTAssertEqual(group.primary.plugin.source, .repository)
    XCTAssertTrue(group.replacesUser)
  }
}
