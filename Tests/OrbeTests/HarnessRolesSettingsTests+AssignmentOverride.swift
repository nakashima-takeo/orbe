import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 役割の優先順の編集面で、workspace の上書きの作成・解除が明示の操作だけで起きること、面の外の契機による
/// 設定 DB の故障で一覧面へ戻ることを守る。
///
/// 壊れると何が起きるか: 行を移動するつもりの `→` で上書きが作られ、グローバルの変更に追従しなくなる。
/// 壊れた設定 DB の上で編集面が残り、保存できない編集を受け付け続ける。
extension HarnessRolesSettingsTests {
  /// workspace タブの `+ この workspace で上書き` と `グローバルを継承に戻す` は、`→` では実行しない。
  func testRoleAssignmentRightArrowNeitherCreatesNorClearsOverride() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-assign-right", git: true)
    let wsId = UUID()
    let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
    try store.setRoleFallbackPriority([opus], for: "ext-role", scope: .global)
    let ctx = makeContext(store: store, dir: repoDir, workspaceId: wsId)
    let (palette, ctrl) = try openRoles(context: ctx)
    let workspaceChain = { store.snapshot().fallback.workspaceRoleChains[wsId]?["ext-role"] }
    palette.render.onTapSegment(1)
    palette.render.selected = try assignListRowIndex(of: "ext-role", in: ctrl)
    palette.render.onActivate()
    XCTAssertTrue(palette.render.onTab())

    palette.render.selected = try assignRowIndex(of: .createOverride, in: ctrl)
    XCTAssertFalse(palette.render.onRight(), "上書きの作成は → では実行しない")
    XCTAssertNil(workspaceChain())
    palette.render.onActivate()
    XCTAssertEqual(workspaceChain(), [opus])

    palette.render.selected = try assignRowIndex(of: .clearOverride, in: ctrl)
    XCTAssertFalse(palette.render.onRight(), "上書きの解除は → では実行しない")
    XCTAssertEqual(workspaceChain(), [opus])
  }

  /// 優先順の編集面を開いている間に、面の外の契機で設定 DB が使えなくなったら編集面を閉じて一覧面へ戻る。
  func testRoleAssignmentReturnsToListOnExternalDatabaseFault() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-external-fault", git: true)
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "m5")], for: "ext-role", scope: .global)
    let ctx = makeContext(store: store, dir: repoDir)
    let (palette, ctrl) = try openRoles(context: ctx)
    palette.render.onTapSegment(1)
    palette.render.selected = try assignListRowIndex(of: "ext-role", in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(
      ctrl.page, .assignment(roleName: "ext-role", scopeTab: .global, returnTo: .list))

    store.close()

    XCTAssertEqual(ctrl.page, .list(.assignments), "外部契機の DB 故障で一覧面へ戻る")
    XCTAssertNil(ctrl.assignmentEditor, "優先順の編集器を破棄する")
    XCTAssertNil(ctrl.overviewError, "失敗理由は一覧面の DB 利用不可の行が示す")
  }
}
