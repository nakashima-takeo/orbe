import XCTest

@testable import OrbeEditorCore

final class ScrollbarVisibilityTests: XCTestCase {
  func testTheLastChangeSetsTheHideDeadline() {
    var visibility = ScrollbarVisibility()
    XCTAssertEqual(visibility.display(at: 0, hideDelay: 0.75), .hidden)

    visibility.noteChange(at: 1)
    XCTAssertEqual(visibility.display(at: 1, hideDelay: 0.75), .shown(until: 1.75))
    visibility.noteChange(at: 1.25)
    let before = visibility.display(at: 2.0.nextDown, hideDelay: 0.75)
    XCTAssertTrue(before.isShown)
    XCTAssertEqual(before.hidesAt, 2)
    let expired = visibility.display(at: 2, hideDelay: 0.75)
    XCTAssertFalse(expired.isShown)
    XCTAssertNil(expired.hidesAt)
  }

  func testHoveringKeepsTheThumbUntilThePointerLeaves() {
    var visibility = ScrollbarVisibility()
    visibility.hover(true, at: 0)
    XCTAssertEqual(visibility.display(at: 1, hideDelay: 0.5), .shown(until: nil))
    visibility.noteChange(at: 1)
    XCTAssertEqual(visibility.display(at: 1, hideDelay: 0.5), .shown(until: nil))
    visibility.hover(false, at: 1.25)
    XCTAssertEqual(visibility.display(at: 1.25, hideDelay: 0.5), .hidden)
  }

  func testDraggingKeepsTheThumbOutsideUntilRelease() {
    var visibility = ScrollbarVisibility()
    visibility.hover(true, at: 0)
    visibility.drag(true, at: 1)
    visibility.hover(false, at: 2)
    XCTAssertEqual(visibility.display(at: 3, hideDelay: 0.5), .shown(until: nil))
    visibility.noteChange(at: 3)
    XCTAssertEqual(visibility.display(at: 3, hideDelay: 0.5), .shown(until: nil))
    visibility.drag(false, at: 3.25)
    XCTAssertEqual(visibility.display(at: 3.25, hideDelay: 0.5), .hidden)
  }

  func testReleaseWinsOverASimultaneousChangeInEitherOrder() {
    var visibility = ScrollbarVisibility()
    visibility.hover(true, at: 0)
    visibility.noteChange(at: 1)
    visibility.hover(false, at: 1)
    XCTAssertEqual(visibility.display(at: 1, hideDelay: 0.5), .hidden)

    visibility.drag(true, at: 2)
    visibility.drag(false, at: 3)
    visibility.noteChange(at: 3)
    XCTAssertEqual(visibility.display(at: 3, hideDelay: 0.5), .hidden)
  }

  func testRepeatedInactiveInputsPreserveAChangeAfterRelease() {
    var visibility = ScrollbarVisibility()
    visibility.drag(true, at: 0)
    visibility.drag(false, at: 1)
    visibility.noteChange(at: 1.25)
    visibility.hover(false, at: 1.5)
    visibility.drag(false, at: 1.5)
    XCTAssertEqual(visibility.display(at: 1.5, hideDelay: 0.5), .shown(until: 1.75))
  }
}
