import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerControlTests {
  func testUnselectedSpawnWakesTheTabBehindTheShownOne() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let shown = try XCTUnwrap(wc.activeTab)

    let tabId = try wc.controlSpawn(
      workspaceId: nil, cwd: nil, command: nil, selects: false, openedByJob: false
    ).get()

    let opened = try XCTUnwrap(wc.controlResolveTab(tabId))
    XCTAssertTrue(waitUntil { opened.surface!.surfacePtr != nil }, "起こしたタブは起きる")
    XCTAssertTrue(wc.activeTab === shown, "選んでいるタブは変わらない")
    XCTAssertTrue(opened.terminal!.isHiddenOrHasHiddenAncestor, "起こしたタブは見えない")
    XCTAssertFalse(shown.terminal!.isHiddenOrHasHiddenAncestor, "見えているタブは変わらない")
  }

  func testUnselectedSpawnIntoAnEmptyShownWorkspaceShowsTheTab() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    XCTAssertNil(wc.activeTab, "前提: 選んでいるタブが無い")

    let tabId = try wc.controlSpawn(
      workspaceId: nil, cwd: nil, command: nil, selects: false, openedByJob: false
    ).get()

    let shown = try XCTUnwrap(wc.activeTab, "起こしたタブが選ばれる")
    XCTAssertEqual(shown.id, tabId)
    XCTAssertTrue(shown.terminal!.window === wc.window, "起こしたタブの端末が窓に載る")
    XCTAssertFalse(shown.terminal!.isHiddenOrHasHiddenAncestor, "起こしたタブが見える")
  }
}
