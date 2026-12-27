import SwiftUI
import XCTest

@testable import Orbe

extension ChromeStatusRowTests {

  private var gap: CGFloat { Chrome.tabGap }
  private var trailing: CGFloat { 80 }
  private var plus: CGFloat { DSSegmentPlus.width }
  private var bar: CGFloat { DSSegmentBar.width }
  func testOverflowRoomSubtractsBarWidthOnlyForMultiTabSegments() {
    let available: CGFloat = 300

    let widths = StatusTabLayout.widths(
      cells([100, 100, 100, 100]),
      in: StatusTabLayout.Row(
        segments: [0..<2, 2..<3, 3..<4], jobStart: 3, plusSegment: 1, worktreeWidth: trailing,
        available: available))

    let room = available - gap * 3 - trailing - plus - bar
    XCTAssertEqual(
      widths.reduce(0, +), room, accuracy: 0.5, "隙間 3・末尾のボタン・連内「＋」・バー 1 本ぶんを引いた room")
    for w in widths { XCTAssertGreaterThanOrEqual(w, Chrome.tabMinWidth, "床は保つ") }
  }

  func testShortAndLongNaturalsClampToFloorAndCapWhenFitting() {
    let widths = StatusTabLayout.widths(
      cells([18, 40, 100, 300]),
      in: StatusTabLayout.Row(
        segments: StatusTabLayout.singletons(count: 4), jobStart: 4, plusSegment: nil,
        worktreeWidth: trailing, available: 800))
    XCTAssertEqual(widths, [Chrome.tabMinWidth, 40, 100, Chrome.tabMaxWidth])
  }

  func testGeometryPlacesBarCellsAndGaps() {
    let geo = StatusTabLayout.geometry(
      widths: [50, 60, 70],
      in: StatusTabLayout.Row(
        segments: [0..<2, 2..<3], jobStart: 2, plusSegment: 0, worktreeWidth: trailing,
        available: 800))
    let second = bar + 110 + plus + gap

    XCTAssertEqual(geo.cells.map(\.x), [bar, bar + 50, second], "バーの後に隙間なし、次の連は「＋」と gap の後")
    XCTAssertEqual(geo.cells.map(\.width), [50, 60, 70])
    XCTAssertEqual(geo.segments.map(\.x), [0, second])
    XCTAssertEqual(
      geo.segments.map(\.width), [bar + 110 + plus, 70], "連 = バー + Σセル + 連内「＋」、単独はセルだけ")
    XCTAssertEqual(
      geo.segments.map(\.cellsMaxX), [bar + 110, second + 70], "セルの並びの右端は「＋」の手前")
    XCTAssertEqual(geo.segments.map(\.isGroup), [true, false], "グループは 2 枚以上の連だけ")
    XCTAssertEqual(geo.width, 800)

    let crowded = StatusTabLayout.geometry(
      widths: [50, 60, 70],
      in: StatusTabLayout.Row(
        segments: [0..<2, 2..<3], jobStart: 1, plusSegment: nil, worktreeWidth: trailing,
        available: 200))
    XCTAssertEqual(
      crowded.segments[1].x, bar + 110 + gap + trailing + gap, "空きが無ければ worktree ボタンに続く")
    XCTAssertEqual(crowded.width, crowded.segments[1].maxX, "最後のタブまでスクロールできる")
  }
}
