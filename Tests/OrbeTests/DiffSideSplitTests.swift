import XCTest

@testable import Orbe

/// 並列の diff の左右の幅を分ける式——境の線を除いた本体の幅が片側の最小幅の 2 倍に満たなければ、覚えている比に依らず
/// 等分で、境は動かせない。
///
/// 壊れると何が起きるか: 並列にする本体の幅の下限や片側の最小幅を変えて、両側の最小幅を確保できない幅でも並列になったとき、
/// 最小幅に収める範囲が空になり、片側の幅が負になったり、境をドラッグすると片側が潰れたりする。
@MainActor
final class DiffSideSplitTests: OrbeTestCase {
  func testABodyTooNarrowForBothMinimumsSplitsEvenlyAndTheDividerDoesNotMove() {
    let minimum = Theme.Layout.editorDiffSideMinWidth
    let width = minimum * 2  // 境の線を除くと、両側の最小幅に 1pt 足りない
    var split = DiffSideSplit.ratio(0.2)

    let widths = split.widths(in: width)
    XCTAssertEqual(widths.left, widths.right, "覚えている比に依らず等分")
    XCTAssertGreaterThanOrEqual(widths.left, 0)
    XCTAssertFalse(widths.isMovable, "境は動かせない")

    XCTAssertFalse(split.moveDivider(toLeft: minimum, in: width), "ドラッグしても分け方は変わらない")
    XCTAssertEqual(split, .ratio(0.2))
  }
}
