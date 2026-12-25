import SwiftUI
import XCTest

@testable import Orbe

extension ChromeStatusRowTests {

  private var gap: CGFloat { Chrome.tabGap }
  private var trailing: CGFloat { 80 }
  private var plus: CGFloat { DSSegmentPlus.width }
  private var bar: CGFloat { DSSegmentBar.width }
  private var accessories: StatusTabLayout.Accessories {
    .init(plusSegment: nil, trailingWidth: trailing)
  }

  func testOverflowRoomSubtractsBarWidthOnlyForMultiTabSegments() {
    let naturals: [CGFloat] = [100, 100, 100, 100]
    let available: CGFloat = 300
    let segments: [Range<Int>] = [0..<2, 2..<3, 3..<4]

    let widths = StatusTabLayout.widths(
      naturals: naturals, segments: segments, available: available,
      accessories: .init(plusSegment: 1, trailingWidth: trailing))

    let room = available - gap * 3 - trailing - plus - bar
    XCTAssertEqual(
      widths.reduce(0, +), room, accuracy: 0.5, "隙間 3・末尾のボタン・連内「＋」・バー 1 本ぶんを引いた room")
    for w in widths { XCTAssertGreaterThanOrEqual(w, Chrome.tabMinWidth, "床は保つ") }
  }

  func testShortAndLongNaturalsClampToFloorAndCapWhenFitting() {
    let widths = StatusTabLayout.widths(
      naturals: [18, 40, 100, 300], segments: StatusTabLayout.singletons(count: 4), available: 800,
      accessories: accessories)
    XCTAssertEqual(widths, [Chrome.tabMinWidth, 40, 100, Chrome.tabMaxWidth])
  }

  func testGeometryPlacesBarCellsAndGaps() {
    let geo = StatusTabLayout.geometry(
      widths: [50, 60, 70], segments: [0..<2, 2..<3], plusSegment: 0)
    let second = bar + 110 + plus + gap

    XCTAssertEqual(geo.cells.map(\.x), [bar, bar + 50, second], "バーの後に隙間なし、次の連は「＋」と gap の後")
    XCTAssertEqual(geo.cells.map(\.width), [50, 60, 70])
    XCTAssertEqual(geo.segments.map(\.x), [0, second])
    XCTAssertEqual(
      geo.segments.map(\.width), [bar + 110 + plus, 70], "連 = バー + Σセル + 連内「＋」、単独はセルだけ")
    XCTAssertEqual(
      geo.segments.map(\.cellsMaxX), [bar + 110, second + 70], "セルの並びの右端は「＋」の手前")
    XCTAssertEqual(geo.segments.map(\.isGroup), [true, false], "グループは 2 枚以上の連だけ")
    XCTAssertEqual(geo.rowEnd, second + 70)
    XCTAssertEqual(geo.count, 3, "タブ総数＝末尾への挿入 index")
  }
}
