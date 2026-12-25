import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceClipboardTests {
  func testExternalLinesSplitOnALoneCarriageReturnAndNeedSeveralCursors() {
    XCTAssertEqual(
      ClipboardText.distribution("a\rb", pieces: nil, entireLine: false, cursors: 2), ["a", "b"])
    XCTAssertNil(ClipboardText.distribution("a\nb", pieces: nil, entireLine: false, cursors: 1))
  }

  func testMixedCursorsCopyLinesForTheEmptyOnes() {
    let text = TextRope("ab\ncd\nef\n")
    let cursors = CursorList(
      .selecting(NSRange(location: 0, length: 1)),
      others: [Cursor(2), Cursor(4), .selecting(NSRange(location: 6, length: 2))])
    let copied = ClipboardText.copy(cursors, text, lineBreak: .lf)
    XCTAssertEqual(copied.pieces, ["a", "cd\n", "ef"])
    XCTAssertEqual(copied.text, "a\ncd\n\nef")
  }
}
