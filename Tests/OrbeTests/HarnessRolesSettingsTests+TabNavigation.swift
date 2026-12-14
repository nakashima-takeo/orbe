import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 役割一覧の `定義・信頼` ⇄ `割り当て` タブ切替（`switchListTab`）での役割名アンカー維持、
/// 同名 2 層時の有効側優先、および切替先に該当役割が無いときの先頭有効行フォールバックを守る。
extension HarnessRolesSettingsTests {
  /// `Tab` / `⇧Tab` 切替で生 index を引き継がず選択役割名のアンカーを維持し、同名 2 層では有効側を優先、
  /// 切替先タブに存在しない役割（不正名・カタログ外割り当て）では先頭有効行へフォールバックすることを検証する。
  func testRoleListTabSwitchAnchorsRoleNamePrefersActiveLayerAndFallsBackToFirstEnabled() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-tab-anchor", git: true)
    let userRoot = try makeDir("role-tab-anchor-user", git: false)
    try writeRole(at: userRoot.appendingPathComponent("roles/alpha.md"))
    try writeRole(at: userRoot.appendingPathComponent("roles/beta.md"))
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/beta.md"))
    try writeRole(at: userRoot.appendingPathComponent("roles/gamma.md"))
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/BadName.md"))
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: nil), for: "outside-only", scope: .global)

    let ctx = makeContext(store: store, dir: repoDir, userRoot: userRoot)
    let (palette, ctrl) = try openRoles(context: ctx)
    let betaUser = HarnessRoleIdentity(name: "beta", source: .user)
    let betaRepo = HarnessRoleIdentity(name: "beta", source: .repository)
    let gammaUser = HarnessRoleIdentity(name: "gamma", source: .user)
    let badRepo = HarnessRoleIdentity(name: "BadName", source: .repository)

    // 1. 定義・信頼 → 割り当て → 定義・信頼 の往復で gamma アンカーがずれずに維持される。
    palette.render.selected = try catalogRowIndex(of: .role(gammaUser), in: ctrl)
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.assignmentListRows[palette.render.selected], .roleName("gamma"))
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(ctrl.catalogRows[palette.render.selected], .role(gammaUser))

    // 2. 同名 2 層（beta: repo 未信頼 / user 有効）→ 割り当てから定義・信頼へ戻ると有効側 user に着地。
    XCTAssertTrue(palette.render.onTab())
    palette.render.selected = try assignListRowIndex(of: "beta", in: ctrl)
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(
      ctrl.catalogRows[palette.render.selected], .role(betaUser),
      "同名 2 層時は有効側（未信頼 repo ではなく有効 user）を優先する")

    // repo 側 beta を信頼して有効・上書き状態にすると、次は有効側 repo へ着地する。
    palette.render.selected = try catalogRowIndex(of: .role(betaRepo), in: ctrl)
    palette.render.onActivate()
    palette.render.onActivate()  // 信頼付与
    palette.render.onLeft()
    XCTAssertTrue(palette.render.onTab())
    palette.render.selected = try assignListRowIndex(of: "beta", in: ctrl)
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(
      ctrl.catalogRows[palette.render.selected], .role(betaRepo),
      "信頼後は有効側となった repository 層へ着地する")

    // 3. 切替先タブに該当役割が無い場合（不正名 BadName / カタログ外 outside-only）は先頭有効行へフォールバック。
    palette.render.selected = try catalogRowIndex(of: .role(badRepo), in: ctrl)
    XCTAssertTrue(palette.render.onTab())
    let firstAssignEnabled = try XCTUnwrap(palette.render.rows.firstIndex(where: \.enabled))
    XCTAssertEqual(palette.render.selected, firstAssignEnabled, "不正名から割り当てタブは先頭有効行")
    XCTAssertEqual(ctrl.assignmentListRows[palette.render.selected], .roleName("alpha"))

    palette.render.selected = try assignListRowIndex(of: "outside-only", in: ctrl)
    XCTAssertTrue(palette.render.onBacktab())
    let firstCatalogEnabled = try XCTUnwrap(palette.render.rows.firstIndex(where: \.enabled))
    XCTAssertEqual(palette.render.selected, firstCatalogEnabled, "カタログ外から定義タブは先頭有効行")
  }

  /// 役割詳細 `.detail(identity)` 経由の割り当て編集・モデル選択で運転中 DB 破損が起きたとき、
  /// `.list(.catalog)` へ復帰して `.role(identity)` に選択復元され `pendingSelection` が残留しないことを検証する。
  func testRoleDetailAssignmentAndModelPickerDbCorruptionRestoresCatalogSelection() throws {
    let zuluId = HarnessRoleIdentity(name: "zulu", source: .repository)
    try verifyRoleCorruption(
      subdir: "role-corrupt-detail-assign", expectedList: .catalog,
      expectedCatalogRow: .role(zuluId)
    ) { env in
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/alpha.md"))
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/zulu.md"))
      env.ctrl.reloadCatalog()
      env.palette.rebuildFromSubpalette(refocus: false)
      env.palette.render.selected = try catalogRowIndex(of: .role(zuluId), in: env.ctrl)
      env.palette.render.onActivate()
      XCTAssertTrue(env.palette.render.onRight())
      env.palette.render.selected = try assignEditRowIndex(of: .cli(.claude), in: env.ctrl)
      return { env.palette.render.onActivate() }
    }
    try verifyRoleCorruption(
      subdir: "role-corrupt-detail-picker", expectedList: .catalog,
      expectedCatalogRow: .role(zuluId)
    ) { env in
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/alpha.md"))
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/zulu.md"))
      try env.ctx.configStore.setRoleAssignment(
        HarnessRoleAssignment(kind: .claude, model: nil), for: "zulu", scope: .global)
      env.ctrl.reloadCatalog()
      env.palette.rebuildFromSubpalette(refocus: false)
      env.palette.render.selected = try catalogRowIndex(of: .role(zuluId), in: env.ctrl)
      env.palette.render.onActivate()
      XCTAssertTrue(env.palette.render.onRight())
      env.palette.render.selected = try assignEditRowIndex(of: .model, in: env.ctrl)
      env.palette.render.onActivate()
      env.palette.render.query = "detail-custom"
      env.palette.render.onQueryChange()
      return { env.palette.render.onActivate() }
    }
  }
}
