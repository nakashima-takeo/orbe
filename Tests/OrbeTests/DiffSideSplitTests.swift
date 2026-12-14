import XCTest

@testable import Orbe

/// 並列の diff の左右の幅を分ける式——左の面の比を 20〜80% に収める。
///
/// 壊れると何が起きるか: 境を端まで引いたとき片側が潰れて読めなくなる、覚えている比が範囲の外なら、本体の幅を変えたときに
/// 片側が潰れる。
@MainActor
final class DiffSideSplitTests: OrbeTestCase {
  func testTheDividerStaysBetweenTwentyAndEightyPercent() {
    let width: CGFloat = 1001  // 境の線を除くと 1000
    var split = DiffSideSplit.even

    XCTAssertTrue(split.moveDivider(toLeft: 50, in: width))
    XCTAssertEqual(split.widths(in: width), .init(left: 200, right: 800), "左端は 20%")
    XCTAssertTrue(split.moveDivider(toLeft: 990, in: width))
    XCTAssertEqual(split.widths(in: width), .init(left: 800, right: 200), "右端は 80%")
    XCTAssertFalse(split.moveDivider(toLeft: 950, in: width), "端の先へ引いても分け方は変わらない")
    XCTAssertEqual(DiffSideSplit.ratio(0.05).widths(in: width).left, 200, "覚えている比も範囲に収める")
  }

  /// Changes の中央操作ガター幅（52pt）を差し引いた残りに対しても等分・20〜80% 制限が働く。
  func testDividerWidthSubtractedForActionGutter() {
    let gutter = Theme.Layout.editorDiffActionGutter
    let width = 1000 + gutter
    var split = DiffSideSplit.even
    XCTAssertEqual(split.widths(in: width, dividerWidth: gutter), .init(left: 500, right: 500))
    XCTAssertTrue(split.moveDivider(toLeft: 50, in: width, dividerWidth: gutter))
    XCTAssertEqual(split.widths(in: width, dividerWidth: gutter), .init(left: 200, right: 800))
    XCTAssertTrue(split.moveDivider(toLeft: 990, in: width, dividerWidth: gutter))
    XCTAssertEqual(split.widths(in: width, dividerWidth: gutter), .init(left: 800, right: 200))
  }
}
