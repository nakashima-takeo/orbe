import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `select: false` の `spawn`（人の画面を変えずに、裏でタブを起こす）が、前面の workspace でどう見えるか。
extension WindowControllerControlTests {
  /// 前面の workspace へ `select: false` で起こしたタブは、隠れたまま起き、見えているタブを変えない。
  ///
  /// 壊れると何が起きるか: agent が裏で起こしたタブに画面が切り替わり、人が打っている文字が別のシェルに入る。
  func testUnselectedSpawnWakesTheTabBehindTheShownOne() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let shown = try XCTUnwrap(wc.activeTab)

    let tabId = try wc.controlSpawn(workspaceId: nil, cwd: nil, command: nil, selects: false).get()

    let opened = try XCTUnwrap(wc.controlResolveTab(tabId))
    XCTAssertTrue(waitUntil { opened.surface!.surfacePtr != nil }, "起こしたタブは起きる")
    XCTAssertTrue(wc.activeTab === shown, "選んでいるタブは変わらない")
    XCTAssertTrue(opened.terminal!.isHiddenOrHasHiddenAncestor, "起こしたタブは見えない")
    XCTAssertFalse(shown.terminal!.isHiddenOrHasHiddenAncestor, "見えているタブは変わらない")
  }

  /// タブが 0 枚の前面の workspace へ起こしたタブは、`select: false` でも選んで見せる。
  ///
  /// 壊れると何が起きるか: タブがあるのに画面は空のままで、起こしたタブが人から見えない。
  func testUnselectedSpawnIntoAnEmptyShownWorkspaceShowsTheTab() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    XCTAssertNil(wc.activeTab, "前提: 選んでいるタブが無い")

    let tabId = try wc.controlSpawn(workspaceId: nil, cwd: nil, command: nil, selects: false).get()

    let shown = try XCTUnwrap(wc.activeTab, "起こしたタブが選ばれる")
    XCTAssertEqual(shown.id, tabId)
    XCTAssertTrue(shown.terminal!.window === wc.window, "起こしたタブの端末が窓に載る")
    XCTAssertFalse(shown.terminal!.isHiddenOrHasHiddenAncestor, "起こしたタブが見える")
  }
}
