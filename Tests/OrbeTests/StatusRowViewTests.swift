import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class StatusRowViewTests: OrbeTestCase {

  private let gap = Chrome.tabGap
  private let bar = DSSegmentBar.width
  private let rowWidth: CGFloat = 800

  private func geometry(
    plusSegment: Int? = nil, jobStart: Int = 3
  ) -> StatusTabLayout.Geometry {
    StatusTabLayout.geometry(
      widths: Array(repeating: 100, count: 6),
      in: StatusTabLayout.Row(
        segments: [0..<3, 3..<4, 4..<6], jobStart: jobStart, plusSegment: plusSegment,
        worktreeWidth: 80, available: rowWidth))
  }

  private func session(
    _ source: Orbe.DragSession.Source, translation: CGFloat = 0, dropIndex: Int = 0,
    plusSegment: Int? = nil, jobStart: Int = 3
  ) -> Orbe.DragSession {
    Orbe.DragSession(
      source: source, start: .zero,
      geometry: geometry(plusSegment: plusSegment, jobStart: jobStart),
      translation: translation, dropIndex: dropIndex)
  }

  func testStripDefaultsToSingletonsWhenSegmentsNotProvided() {
    XCTAssertEqual(TabStrip(titles: ["a", "b", "c"]).ranges, [0..<1, 1..<2, 2..<3], "無ければ単独")
    XCTAssertEqual(
      TabStrip(titles: ["a", "b", "c"], segments: [0..<2, 2..<3]).ranges, [0..<2, 2..<3],
      "流し込まれた連はそのまま")
  }

  func testPlusSegmentIsTheSegmentOfTheSelectedTab() {
    let strip = TabStrip(
      titles: ["a", "b", "c", "d"], segments: [0..<2, 2..<3, 3..<4], jobStart: 2)
    XCTAssertEqual(strip.plusSegment(for: .tab(1)), 0)
    XCTAssertEqual(strip.plusSegment(for: .tab(2)), 1, "1 枚の連")
    XCTAssertNil(strip.plusSegment(for: .tab(3)), "ジョブのタブ")
    XCTAssertNil(strip.plusSegment(for: .empty))
    XCTAssertNil(strip.plusSegment(for: .tab(4)))
  }

  func testCellDropIndexUsesPreRemovalIndexing() {
    XCTAssertEqual(StatusRowView.dropIndex(session(.tab(1))), 1, "自分の位置")
    XCTAssertEqual(
      StatusRowView.dropIndex(session(.tab(1), translation: 60)), 2, "隣の中心手前＝直後（実移動なし）")
    XCTAssertEqual(StatusRowView.dropIndex(session(.tab(1), translation: 110)), 3, "隣の中心を越えた＝その後ろ")
    XCTAssertEqual(StatusRowView.dropIndex(session(.tab(1), translation: -60)), 1, "左隣の中心手前")
    XCTAssertEqual(StatusRowView.dropIndex(session(.tab(1), translation: -110)), 0, "左隣の中心を越えた＝先頭")
  }

  func testCellDropIndexIsClampedToItsSegment() {
    XCTAssertEqual(
      StatusRowView.dropIndex(session(.tab(1), translation: 1000)), 3, "右端 = upperBound")
    XCTAssertEqual(
      StatusRowView.dropIndex(session(.tab(1), translation: -1000)), 0, "左端 = lowerBound")
    XCTAssertEqual(StatusRowView.dropIndex(session(.tab(4), translation: -1000)), 4, "後ろの連の左端で止まる")
  }

  func testCellOffsetIsClampedInsideItsSegment() {
    XCTAssertEqual(StatusRowView.cellOffset(session(.tab(1), translation: 30)), 30, "器の中は追従")
    XCTAssertEqual(StatusRowView.cellOffset(session(.tab(1), translation: 1000)), 100, "右端で張り付く")
    XCTAssertEqual(StatusRowView.cellOffset(session(.tab(1), translation: -1000)), -100, "左端で張り付く")
  }

  func testCellCaretSitsOnCellBoundaryWithinSegment() {
    XCTAssertEqual(
      StatusRowView.insertionCaretX(session(.tab(1), dropIndex: 0)), bar - 1, "先頭セルの左端")
    XCTAssertEqual(
      StatusRowView.insertionCaretX(session(.tab(1), dropIndex: 2)), bar + 200 - 1, "セル 2 の左端")
    XCTAssertEqual(
      StatusRowView.insertionCaretX(session(.tab(1), dropIndex: 3, plusSegment: 0)), bar + 300 - 1,
      "連の右端は連内「＋」の手前")
  }

  func testDragStructureFollowsSegmentationNotJustTabIds() {
    let before = TabStrip(titles: ["a", "b", "c"], tabIds: [1, 2, 3], segments: [0..<1, 1..<3])
    let merged = TabStrip(titles: ["a", "b", "c"], tabIds: [1, 2, 3], segments: [0..<2, 2..<3])
    let retitled = TabStrip(titles: ["a", "B", "c"], tabIds: [1, 2, 3], segments: [0..<1, 1..<3])

    XCTAssertEqual(before.tabIds, merged.tabIds, "前提: 集合と順序は同じ")
    XCTAssertNotEqual(before.dragStructure, merged.dragStructure, "連の分割が変われば変わる")
    XCTAssertEqual(before.dragStructure, retitled.dragStructure, "タイトルだけでは変わらない")
  }

  func testDiscardedDragNeitherResumesNorCommits() {
    var state = DragState()
    state.track(source: .tab(1), start: CGPoint(x: 10, y: 5), translation: 8, geometry: geometry())
    XCTAssertNotNil(state.session, "前提: 掴んでいる")

    state.discard()
    XCTAssertNil(state.session, "破棄で掴みは消える")
    state.track(source: .tab(1), start: CGPoint(x: 10, y: 5), translation: 40, geometry: geometry())
    XCTAssertNil(state.session, "同じ掴みの続きでは復活しない")
    XCTAssertNil(state.end(), "破棄後の onEnded は commit しない")

    state.track(source: .tab(2), start: CGPoint(x: 99, y: 5), translation: 0, geometry: geometry())
    XCTAssertEqual(state.session?.source, .tab(2), "別の掴みは起こせる")
    XCTAssertEqual(state.end()?.source, .tab(2), "その掴みは commit される")
    XCTAssertNil(state.session, "commit 後は畳まれる")
  }

  func testSegmentDropIndexSnapsToSegmentBoundaries() {
    XCTAssertEqual(StatusRowView.dropIndex(session(.segment(0))), 0, "自分の左境界")
    let ownCenter = (bar + 300) / 2
    let neighborCenter = bar + 300 + gap + 50
    let toNeighborCenter = neighborCenter - ownCenter
    XCTAssertEqual(
      StatusRowView.dropIndex(session(.segment(0), translation: toNeighborCenter - 5)), 3,
      "隣の中心手前＝自連の右境界")
    XCTAssertEqual(
      StatusRowView.dropIndex(session(.segment(0), translation: toNeighborCenter + 5)), 4,
      "隣の中心を越えた＝その後ろ")
    XCTAssertEqual(StatusRowView.dropIndex(session(.segment(0), translation: 1000)), 6, "末尾 = タブ総数")
    XCTAssertEqual(StatusRowView.dropIndex(session(.segment(2), translation: -1000)), 0, "先頭")
  }

  func testSegmentDragStaysOnItsOwnSide() {
    func dropIndex(_ segment: Int, _ translation: CGFloat) -> Int {
      StatusRowView.dropIndex(session(.segment(segment), translation: translation, jobStart: 1))
    }
    func caretX(_ segment: Int, dropIndex: Int) -> CGFloat {
      StatusRowView.insertionCaretX(session(.segment(segment), dropIndex: dropIndex, jobStart: 1))
    }
    let leftEnd = bar + 300
    let jobStart = rowWidth - (bar + 200) - gap - 100

    XCTAssertEqual(dropIndex(0, 1000), 3, "左の並びの末尾で止まる")
    XCTAssertEqual(dropIndex(2, -1000), 3, "右端の並びの先頭で止まる")
    XCTAssertEqual(dropIndex(1, 1000), 6)
    XCTAssertEqual(caretX(0, dropIndex: 3), leftEnd + gap / 2 - 1)
    XCTAssertEqual(caretX(2, dropIndex: 3), jobStart - gap / 2 - 1)
    XCTAssertEqual(
      caretX(1, dropIndex: 6), rowWidth - StatusRowView.caretWidth, "行の右端の内側に収まる")
  }

  func testSegmentCaretSitsInGapCenter() {
    let seg2X = bar + 400 + gap * 2
    XCTAssertEqual(
      StatusRowView.insertionCaretX(session(.segment(0), dropIndex: 4)), seg2X - gap / 2 - 1)
    XCTAssertEqual(
      StatusRowView.insertionCaretX(session(.segment(0), dropIndex: 6)),
      seg2X + bar + 200 + gap / 2 - 1)
    XCTAssertEqual(
      StatusRowView.insertionCaretX(session(.segment(2), dropIndex: 0)), 0, "先頭は 0 で止める")
  }
}
