import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerReconnectTests {
  func testTheRenameFieldKeepsItsKeysWhileTabsAppearOutOfSight() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
    try XCTUnwrap(wc.window as? OrbeWindowFake).isKey = true
    pumpMain(until: { wc.window.firstResponder is SurfaceView }, "前提: 端末が焦点を持つ")
    wc.beginTabRename()
    let isFocused = { wc.window.firstResponder is NSTextView }
    pumpMain(until: isFocused, "前提: 改名欄が焦点を持つ")

    tabTerminals.finishListing([try running(1), try running(9)])
    for workspace in [front, back] {
      _ = try wc.session.controlSpawn(
        workspaceId: workspace, cwd: "/tmp", command: nil, selects: false, openedByJob: true
      ).get()
    }
    pumpMain(until: { wc.current.tabs.allSatisfy(\.activated) }, "前面のタブが起動しない")
    nextTurn()

    XCTAssertTrue(
      isFocused(), "改名欄が焦点を失っている: \(String(describing: wc.window.firstResponder))")
    XCTAssertEqual(wc.statusModel.editingIndex, 0)
    insertText("a", into: wc.window)
    XCTAssertTrue(wc.statusModel.editingText.contains("a"), wc.statusModel.editingText)
  }
}
