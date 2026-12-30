import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerControlTests {
  func testUnselectedSpawnWakesTheTabBehindTheShownOne() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let shown = try XCTUnwrap(wc.activeTab)

    let tabId = try wc.session.controlSpawn(
      workspaceId: nil, cwd: nil, command: nil, selects: false, openedByJob: false
    ).get()

    let opened = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    XCTAssertTrue(
      waitUntil { opened.terminalBody?.terminal.hasRunningShell == true }, "起こしたタブは起きる")
    XCTAssertTrue(wc.activeTab === shown, "選んでいるタブは変わらない")
    XCTAssertNil(wc.tabFace(of: opened), "見えないタブの画面を作っている")
    XCTAssertFalse(wc.tabFace(of: shown)!.view.isHiddenOrHasHiddenAncestor, "見えているタブは変わらない")
  }

  func testUnselectedSpawnIntoAnEmptyShownWorkspaceShowsTheTab() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    XCTAssertNil(wc.activeTab, "前提: 選んでいるタブが無い")

    let tabId = try wc.session.controlSpawn(
      workspaceId: nil, cwd: nil, command: nil, selects: false, openedByJob: false
    ).get()

    let shown = try XCTUnwrap(wc.activeTab, "起こしたタブが選ばれる")
    XCTAssertEqual(shown.id, tabId)
    XCTAssertTrue(wc.tabFace(of: shown)!.view.window === wc.window, "起こしたタブの端末が窓に載る")
    XCTAssertFalse(wc.tabFace(of: shown)!.view.isHiddenOrHasHiddenAncestor, "起こしたタブが見える")
  }
}
