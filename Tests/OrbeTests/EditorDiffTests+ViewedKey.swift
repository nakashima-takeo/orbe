import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private var viewedKey: NSEvent { .key("v", []) }

  func testVTogglesViewedFromTheDiffBody() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    guard case .pullRequest(let state) = diff.id.kind else { return XCTFail("前提: PR の diff") }
    let window = try XCTUnwrap(pane.window)
    pane.focusDiff(try XCTUnwrap(diff.newSurface))

    XCTAssertTrue(pane.handleViewedKey(viewedKey))
    XCTAssertTrue(state.isViewed("a.txt"))
    XCTAssertTrue(pane.handleViewedKey(.key("v", [], isRepeat: true)), "繰り返しは飲む")
    XCTAssertTrue(state.isViewed("a.txt"), "繰り返しでは外れない")
    XCTAssertTrue(pane.handleViewedKey(viewedKey))
    XCTAssertFalse(state.isViewed("a.txt"))
    XCTAssertFalse(pane.handleViewedKey(.key("v")), "⌘v は扱わない")
  }

  func testVIsTypedIntoACommentField() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    guard case .pullRequest(let state) = diff.id.kind else { return XCTFail("前提: PR の diff") }
    let surface = try engine(diff.newSurface)
    let window = try XCTUnwrap(pane.window)
    pane.focusDiff(surface)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    XCTAssertNotNil(layer.draft(at: .at(.new, 1)), "前提: 欄に焦点")

    XCTAssertFalse(pane.handleViewedKey(viewedKey))
    XCTAssertFalse(state.isViewed("a.txt"))
  }

  func testVDoesNothingInAChangesDiff() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    pane.focusDiff(try XCTUnwrap(diff.newSurface))
    XCTAssertFalse(pane.handleViewedKey(viewedKey))
  }
}
