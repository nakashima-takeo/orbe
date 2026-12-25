import XCTest

@testable import Orbe

@MainActor
final class DiffSideSplitTests: OrbeTestCase {
  func testTheDividerStaysBetweenTwentyAndEightyPercent() {
    let width: CGFloat = 1001
    var split = DiffSideSplit.even

    XCTAssertTrue(split.moveDivider(toLeft: 50, in: width))
    XCTAssertEqual(split.widths(in: width), .init(left: 200, right: 800), "左端は 20%")
    XCTAssertTrue(split.moveDivider(toLeft: 990, in: width))
    XCTAssertEqual(split.widths(in: width), .init(left: 800, right: 200), "右端は 80%")
    XCTAssertFalse(split.moveDivider(toLeft: 950, in: width), "端の先へ引いても分け方は変わらない")
    XCTAssertEqual(DiffSideSplit.ratio(0.05).widths(in: width).left, 200, "覚えている比も範囲に収める")

    let gutter = Theme.Layout.editorDiffActionGutter
    var gutterSplit = DiffSideSplit.even
    XCTAssertEqual(
      gutterSplit.widths(in: 1000 + gutter, dividerWidth: gutter), .init(left: 500, right: 500))
    XCTAssertTrue(gutterSplit.moveDivider(toLeft: 50, in: 1000 + gutter, dividerWidth: gutter))
    XCTAssertEqual(
      gutterSplit.widths(in: 1000 + gutter, dividerWidth: gutter), .init(left: 200, right: 800))
  }
}
