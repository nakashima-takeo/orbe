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
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "m")], for: "outside-only", scope: .global)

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

  /// 役割詳細 `.detail(identity)` 経由の優先順の編集・共通ピッカーで運転中 DB 破損が起きたとき、
  /// `.list(.catalog)` へ復帰して `.role(identity)` に選択復元され `pendingSelection` が残留しないことを検証する。
  func testRoleDetailAssignmentAndModelPickerDbCorruptionRestoresCatalogSelection() throws {
    let zuluId = HarnessRoleIdentity(name: "zulu", source: .repository)
    try verifyRoleCorruption(
      subdir: "role-corrupt-detail-assign", expectedList: .catalog,
      expectedCatalogRow: .role(zuluId)
    ) { env in
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/alpha.md"))
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/zulu.md"))
      try env.ctx.configStore.setRoleFallbackPriority(
        [HarnessFallbackCandidate(kind: .claude, model: "m-zulu")], for: "zulu", scope: .global)
      env.ctrl.reloadCatalog()
      env.palette.rebuildFromSubpalette(refocus: false)
      env.palette.render.selected = try catalogRowIndex(of: .role(zuluId), in: env.ctrl)
      env.palette.render.onActivate()
      XCTAssertTrue(env.palette.render.onRight())
      env.palette.render.selected = try assignRowIndex(of: .candidate(0), in: env.ctrl)
      return { env.palette.render.onDelete() }
    }
    try verifyRoleCorruption(
      subdir: "role-corrupt-detail-picker", expectedList: .catalog,
      expectedCatalogRow: .role(zuluId)
    ) { env in
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/alpha.md"))
      try writeRole(at: env.repoDir.appendingPathComponent(".orbe/roles/zulu.md"))
      env.ctrl.reloadCatalog()
      env.palette.rebuildFromSubpalette(refocus: false)
      env.palette.render.selected = try catalogRowIndex(of: .role(zuluId), in: env.ctrl)
      env.palette.render.onActivate()
      XCTAssertTrue(env.palette.render.onRight())
      env.palette.render.selected = try assignRowIndex(of: .add, in: env.ctrl)
      env.palette.render.onActivate()
      env.palette.render.query = "claude detail-custom"
      env.palette.render.onQueryChange()
      return { env.palette.render.onActivate() }
    }
  }

  /// 設定 DB 利用不可時の `割り当て` タブ（全行非活性）で旧タブの生 index を残留させず、
  /// 非活性行アンカーを拾って `定義・信頼` 側の選択が上へずれないことを検証する。
  func testRoleListTabSwitchWhenDbUnavailableClearsRawIndexAndIgnoresDisabledAnchor() throws {
    let refused = HarnessConfigStore(opening: .refused("locked"))
    let repoDir = try makeDir("role-tab-db-off", git: true)
    let userRoot = try makeDir("role-tab-db-off-user", git: false)
    try writeRole(at: userRoot.appendingPathComponent("roles/alpha.md"))
    try writeRole(at: userRoot.appendingPathComponent("roles/beta.md"))
    try writeRole(at: userRoot.appendingPathComponent("roles/gamma.md"))

    let (palette, ctrl) = try openRoles(
      context: makeContext(store: refused, dir: repoDir, userRoot: userRoot))
    let alphaUser = HarnessRoleIdentity(name: "alpha", source: .user)
    let gammaUser = HarnessRoleIdentity(name: "gamma", source: .user)

    // 1. 定義・信頼で gamma（index 3）を選択 → 割り当てタブへ切替で生 index を残留させない。
    let gammaIdx = try catalogRowIndex(of: .role(gammaUser), in: ctrl)
    XCTAssertGreaterThan(gammaIdx, 1)
    palette.render.selected = gammaIdx
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.page, .list(.assignments))
    XCTAssertTrue(palette.render.rows.allSatisfy { !$0.enabled }, "前提: DB 不可時は全行非活性")
    XCTAssertEqual(palette.render.selected, 0, "全行非活性時は旧タブの生 index を残留させない")

    // 2. 定義・信頼へ戻ると非活性行 beta をアンカーに拾わず先頭有効行 alpha に着地し、再往復でもずれない。
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(ctrl.catalogRows[palette.render.selected], .role(alphaUser))
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(palette.render.selected, 0)
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(ctrl.catalogRows[palette.render.selected], .role(alphaUser))

    // 3. 仮に非活性な割り当て行（gamma）に selected が置かれていても非活性行アンカーを拾わない。
    XCTAssertTrue(palette.render.onTab())
    palette.render.selected = try assignListRowIndex(of: "gamma", in: ctrl)
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(
      ctrl.catalogRows[palette.render.selected], .role(alphaUser),
      "非活性行の役割名をアンカーに拾わず先頭有効行へ着地する")
  }

  /// ファイル不在の信頼記録と保存済みの役割の優先順の双方が残る役割で、`定義・信頼` ⇄ `割り当て` 往復時に
  /// `.absentTrust(name)` へ対称着地することを検証する。
  func testRoleListTabSwitchRoundTripsAbsentTrustWithSavedAssignmentSymmetrically() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-tab-absent-sym", git: true)
    let userRoot = try makeDir("role-tab-absent-sym-user", git: false)
    try writeRole(at: userRoot.appendingPathComponent("roles/alpha.md"))

    let ctx = makeContext(store: store, dir: repoDir, userRoot: userRoot)
    let scope = try XCTUnwrap(ctx.repositoryTarget?.scope)
    try store.setTrust(
      scope: scope, kind: .role, name: "gone-assigned",
      digestSHA256: String(repeating: "a", count: 64))
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "m")], for: "gone-assigned", scope: .global)

    let (palette, ctrl) = try openRoles(context: ctx)
    let absentIdx = try catalogRowIndex(of: .absentTrust("gone-assigned"), in: ctrl)
    let firstEnabledIdx = try XCTUnwrap(palette.render.rows.firstIndex(where: \.enabled))
    XCTAssertNotEqual(absentIdx, firstEnabledIdx, "前提: 不在信頼行は先頭有効行とは別行")

    // 1. 定義・信頼（不在信頼行）→ 割り当て（カタログ外の割り当て行）→ 定義・信頼（不在信頼行）の往復対称。
    palette.render.selected = absentIdx
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.assignmentListRows[palette.render.selected], .roleName("gone-assigned"))
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(
      ctrl.catalogRows[palette.render.selected], .absentTrust("gone-assigned"),
      "復路でも先頭有効行へ飛ばされず対応する不在信頼行へ対称着地する")

    // 2. セグメントクリック切替でも同様に対称着地する。
    palette.render.onTapSegment(1)
    XCTAssertEqual(ctrl.assignmentListRows[palette.render.selected], .roleName("gone-assigned"))
    palette.render.onTapSegment(0)
    XCTAssertEqual(ctrl.catalogRows[palette.render.selected], .absentTrust("gone-assigned"))
  }

  /// カタログ役割 0 件・不在信頼 0 件かつ警告バナーあり（`定義・信頼` タブが 2 行以上の全行非活性）のとき、
  /// `割り当て` タブの 2 件目以降からの復路（`.catalogTabAnchor`）および存在しない行指定復帰（`.catalogRow`）でも
  /// 旧画面の生 index を残留させず `0` へクリアすることを検証する。
  func testRoleListResolveCatalogSelectionClearsRawIndexWhenAllCatalogRowsDisabled() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let userRoot = try makeDir("role-tab-all-disabled-user", git: false)
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "m")], for: "outside-a", scope: .global)
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "m")], for: "outside-b", scope: .global)

    let (palette, ctrl) = try openRoles(
      context: makeContext(store: store, dir: nil, userRoot: userRoot))
    XCTAssertGreaterThanOrEqual(
      palette.render.rows.count, 2, "前提: 対象未解決バナー＋空行で 2 行以上")
    XCTAssertTrue(palette.render.rows.allSatisfy { !$0.enabled }, "前提: 定義・信頼タブは全行非活性")

    // 1. 割り当てタブの 2 件目以降を選択 → ⇧Tab 復路（.catalogTabAnchor）で生 index を残留させない。
    XCTAssertTrue(palette.render.onTab())
    let secondAssignIdx = try assignListRowIndex(of: "outside-b", in: ctrl)
    XCTAssertGreaterThan(secondAssignIdx, 1)
    palette.render.selected = secondAssignIdx
    XCTAssertTrue(palette.render.onBacktab())
    XCTAssertEqual(ctrl.page, .list(.catalog))
    XCTAssertEqual(
      palette.render.selected, 0,
      "定義・信頼タブが全行非活性でも復路で旧タブの生 index を残留させない")

    // 2. .catalogRow フォールバック経路でも非 0 の生 index を残留させない。
    palette.render.selected = palette.render.rows.count - 1
    XCTAssertGreaterThan(palette.render.selected, 0)
    ctrl.returnToList(
      tab: .catalog,
      selectingCatalog: .role(HarnessRoleIdentity(name: "missing", source: .repository)))
    XCTAssertEqual(
      palette.render.selected, 0,
      ".catalogRow のフォールバックでも全行非活性時に 0 へクリアする")
  }
}
