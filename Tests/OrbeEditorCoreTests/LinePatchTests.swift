import XCTest

@testable import OrbeEditorCore

final class LinePatchTests: XCTestCase {

  func testBothAbsentIsNoOp() {
    let result = LinePatch.apply(
      old: .absent, new: .absent, selection: .init(oldLines: [0], newLines: [0]),
      direction: .forward)
    XCTAssertEqual(result, .init(content: .absent, changed: false))
  }

  func testAbsentToPresentStagesAndReversesByPhysicalLines() {
    let newText = "a\r\nb\r\nc\r\n"
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [0]), direction: .forward),
      .init(content: .present("a\r\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [0, 2]),
        direction: .forward),
      .init(content: .present("a\r\nc\r\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [3, 99, -1]),
        direction: .forward),
      .init(content: .absent, changed: false))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [1]), direction: .reverse),
      .init(content: .present("a\r\nc\r\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [0, 1, 2]),
        direction: .reverse),
      .init(content: .absent, changed: true))
  }

  func testAbsentToPresentWithEmptyFile() {
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(""), selection: .init(newLines: [0]), direction: .forward),
      .init(content: .present(""), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(""), selection: .init(newLines: []), direction: .forward),
      .init(content: .absent, changed: false))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(""), selection: .init(newLines: [0]), direction: .reverse),
      .init(content: .absent, changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(""), selection: .init(newLines: [1]), direction: .reverse),
      .init(content: .present(""), changed: false))
  }

  func testPresentToAbsentIsDualOfAbsentToPresent() {
    let oldText = "one\ntwo\nthree"
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(oldText), new: .absent, selection: .init(oldLines: [0]), direction: .forward),
      .init(content: .present("two\nthree"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(oldText), new: .absent, selection: .init(oldLines: [0, 1, 2]),
        direction: .forward),
      .init(content: .absent, changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(oldText), new: .absent, selection: .init(oldLines: [0, 2]),
        direction: .reverse),
      .init(content: .present("one\nthree"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .absent, selection: .init(oldLines: [0]), direction: .forward),
      .init(content: .absent, changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .absent, selection: .init(oldLines: [0]), direction: .reverse),
      .init(content: .present(""), changed: true))
  }

  func testDiffAgainstEmptyCoversLeadingTrailingAndUnsharedCases() {
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\nb\n"), selection: .init(newLines: [0]),
        direction: .forward),
      .init(content: .present("a\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\nb\n"), selection: .init(newLines: [0, 1]),
        direction: .reverse),
      .init(content: .present(""), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("\na\nb"), selection: .init(newLines: [1]),
        direction: .forward),
      .init(content: .present("\na"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("\na\nb"), selection: .init(newLines: [1, 2]),
        direction: .reverse),
      .init(content: .present(""), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\nb"), selection: .init(oldLines: [0], newLines: [0]),
        direction: .forward),
      .init(content: .present("a"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\nb"), selection: .init(oldLines: [0]),
        direction: .forward),
      .init(content: .present(""), changed: false))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\r\nb"), selection: .init(newLines: [0]),
        direction: .forward),
      .init(content: .present("a\r\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("\na\r\nb\r\n"), selection: .init(newLines: [1]),
        direction: .forward),
      .init(content: .present("\na\r\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb\n"), new: .present(""), selection: .init(oldLines: [0]),
        direction: .forward),
      .init(content: .present("b\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb\n"), new: .present(""), selection: .init(oldLines: [0]),
        direction: .reverse),
      .init(content: .present("a\n"), changed: true))
  }

  func testHunkAndLineSelectionAndUnchangedLinesExclusion() {
    let old = "1\n2\n3\n4\n5\n"
    let new = "1\nTWO\nTHREE\n4\nFIVE\n"
    let hunks = LineDiff.hunks(old: old, new: new, limit: LineDiff.diff)
    XCTAssertEqual(hunks.count, 2)

    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .hunk(hunks[0]), direction: .forward),
      .init(content: .present("1\nTWO\nTHREE\n4\n5\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .hunk(hunks[1]), direction: .reverse),
      .init(content: .present("1\nTWO\nTHREE\n4\n5\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new),
        selection: .init(oldLines: [0, 1, 3], newLines: [0, 1, 3]), direction: .forward),
      .init(content: .present("1\n3\nTWO\n4\n5\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new),
        selection: .init(oldLines: [0, 1, 3], newLines: [0, 1, 3]), direction: .reverse),
      .init(content: .present("1\n2\nTHREE\n4\nFIVE\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new),
        selection: .init(oldLines: [0, 3], newLines: [0, 3]), direction: .forward),
      .init(content: .present(old), changed: false))
  }

  func testALineInTheMiddleOfAHunkKeepsItsPlaceWhenItIsPaired() {
    let old = "let a = 1\nlet b = 1\nlet c = 1\n"
    let new = "let a = 2\nlet b = 2\nlet c = 2\n"
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [1], newLines: [1]),
        direction: .forward),
      .init(content: .present("let a = 1\nlet b = 2\nlet c = 1\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [1], newLines: [1]),
        direction: .reverse),
      .init(content: .present("let a = 2\nlet b = 1\nlet c = 2\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(newLines: [1]),
        direction: .forward),
      .init(content: .present("let a = 1\nlet b = 1\nlet b = 2\nlet c = 1\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("x\nlet a = 1\n"), new: .present("x\nlet a = 2\nadded"),
        selection: .init(oldLines: [1], newLines: [1]), direction: .forward),
      .init(content: .present("x\nlet a = 2\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb\nc\n"), new: .present("A\nB\nC\n"),
        selection: .init(oldLines: [1], newLines: [1]), direction: .forward),
      .init(content: .present("a\nc\nB\n"), changed: true))
  }

  func testTrailingNewlineSentinelPreservesPosition() {
    let old = "a\nb\n"
    let new = "a\nB"
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [1], newLines: [1]),
        direction: .forward),
      .init(content: .present("a\nB\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [1], newLines: [1]),
        direction: .reverse),
      .init(content: .present("a\nb"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [2]),
        direction: .reverse),
      .init(content: .present("a\nB\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb"), new: .present("a\nB\n"),
        selection: .init(oldLines: [1], newLines: [1]), direction: .forward),
      .init(content: .present("a\nB"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb"), new: .present("a\nB\n"), selection: .init(newLines: [2]),
        direction: .forward),
      .init(content: .present("a\nb\n"), changed: true))
  }

  func testBareCarriageReturnPrevention() {
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\r\nb"), new: .present("a\r\nc"), selection: .init(oldLines: [1]),
        direction: .forward),
      .init(content: .present("a\r\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\r\nb\r"), new: .present("a\r\nc\r"),
        selection: .init(oldLines: [1], newLines: [1]), direction: .forward),
      .init(content: .present("a\r\nc\r"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\r\n"), new: .present("a\r"), selection: .init(oldLines: [1]),
        direction: .forward),
      .init(content: .present("a\r"), changed: true))
  }

  func testByteExactComparisonDistinguishesNFCAndNFD() {
    let nfc = "caf\u{E9}\n"
    let nfd = "cafe\u{301}\n"
    XCTAssertEqual(nfc, nfd, "前提: String.== では等しい")
    let hunks = LineDiff.hunks(old: nfc, new: nfd, limit: LineDiff.diff)
    XCTAssertEqual(hunks.count, 1)

    let applied = LinePatch.apply(
      old: .present(nfc), new: .present(nfd), selection: .hunk(hunks[0]), direction: .forward)
    XCTAssertTrue(applied.changed)
    if case .present(let text) = applied.content {
      XCTAssertTrue(text.utf8.elementsEqual(nfd.utf8))
    } else {
      XCTFail("present を期待")
    }

    let untouched = LinePatch.apply(
      old: .present(nfc), new: .present(nfd), selection: .init(), direction: .forward)
    XCTAssertFalse(untouched.changed)
    if case .present(let text) = untouched.content {
      XCTAssertTrue(text.utf8.elementsEqual(nfc.utf8))
    } else {
      XCTFail("present を期待")
    }
  }

  func testPartialSliceOfPureInsertionHunk() {
    let old = "a\nd\n"
    let new = "a\nb1\nb2\nb3\nd\n"
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(newLines: [2]),
        direction: .forward),
      .init(content: .present("a\nb2\nd\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(newLines: [2]),
        direction: .reverse),
      .init(content: .present("a\nb1\nb3\nd\n"), changed: true))
  }
}
