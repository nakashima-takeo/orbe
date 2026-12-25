import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfaceMouseTests {
  func pointer(_ opened: Opened) throws -> MouseSelection {
    try XCTUnwrap((opened.surface.placed.view as? MetalTextView)?.pointer)
  }

  func frames(_ pointer: MouseSelection, _ count: Int, clock: inout CFTimeInterval) {
    for _ in 0..<count {
      clock += 0.1
      pointer.frame(now: clock)
    }
  }

  func position(_ opened: Opened) -> SIMD2<Double> {
    opened.surface.placed.scroll.peek(at: 0).position
  }

  func testDraggingBelowTheTextAutoscrollsAndExtends() throws {
    let opened = try open((0..<500).map { "row \($0)" }.joined(separator: "\n"))
    _ = host(opened, size: CGSize(width: 600, height: 400))
    let config = opened.surface.config
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    try mouse(opened, .leftMouseDown, at: point(opened, row: 1, column: 1))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 200, y: 400 + config.lineHeight))
    XCTAssertTrue(pointer.isAutoscrolling)
    frames(pointer, 2, clock: &clock)
    let visibleRows = (400 - config.topInset) / config.lineHeight
    let near = max(30, visibleRows * 2) * 0.1 * config.lineHeight
    XCTAssertEqual(position(opened).y, Double(near), accuracy: 0.5, "最初のコマは時刻を取るだけ")
    let text = opened.document.text
    let (first, visible) = opened.surface.viewportLines
    let bottom = Int((first + visible - 0.01).rounded(.down))
    XCTAssertEqual(
      opened.surface.caretLocation, NSMaxRange(text.contentRange(ofRow: bottom)),
      "ポインタが行より右なら、下端の行の行末")
    XCTAssertEqual(opened.surface.selectedRange.location, text.lineStart(1) + 1)
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 200, y: 400 + 5 * config.lineHeight))
    let before = position(opened).y
    frames(pointer, 1, clock: &clock)
    XCTAssertEqual(
      position(opened).y - before, Double(max(200, visibleRows * 12) * 0.1 * config.lineHeight),
      accuracy: 0.5, "遠くへ外すほど速い")
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 3, column: 1))
    XCTAssertFalse(pointer.isAutoscrolling, "本文の上へ戻れば止まる")
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 200, y: 400 + config.lineHeight))
    try mouse(opened, .leftMouseUp, at: CGPoint(x: 200, y: 400 + config.lineHeight))
    XCTAssertFalse(pointer.isAutoscrolling, "離せば止まる")
    let stopped = position(opened)
    frames(pointer, 1, clock: &clock)
    XCTAssertEqual(position(opened), stopped, "離した後のコマは何もしない")
  }

  func testDraggingAboveTheTextAutoscrollsAtTheSameSpeed() throws {
    let opened = try open((0..<500).map { "row \($0)" }.joined(separator: "\n"))
    _ = host(opened, size: CGSize(width: 600, height: 400))
    opened.surface.scroll(toFirstLine: 200)
    let config = opened.surface.config
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    try mouse(opened, .leftMouseDown, at: point(opened, row: 5, column: 1))
    try mouse(
      opened, .leftMouseDragged, at: CGPoint(x: 200, y: config.topInset - config.lineHeight))
    let start = position(opened).y
    frames(pointer, 2, clock: &clock)
    let visibleRows = (400 - config.topInset) / config.lineHeight
    XCTAssertEqual(
      start - position(opened).y, Double(max(30, visibleRows * 2) * 0.1 * config.lineHeight),
      accuracy: 0.5)
    try mouse(opened, .leftMouseUp, at: CGPoint(x: 200, y: config.topInset - config.lineHeight))
  }

  func testDraggingBelowFollowsThePointerColumnUntilTheLastLine() throws {
    let opened = try open(
      (0..<40).map { "row \($0) " + String(repeating: "x", count: 40) }.joined(separator: "\n"))
    _ = host(opened, size: CGSize(width: 600, height: 400))
    let config = opened.surface.config
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    let x = point(opened, row: 0, column: 5).x
    try mouse(opened, .leftMouseDown, at: point(opened, row: 1, column: 1))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: x, y: 400 + config.lineHeight))
    frames(pointer, 2, clock: &clock)
    let text = opened.document.text
    let (first, visible) = opened.surface.viewportLines
    let bottom = Int((first + visible - 0.01).rounded(.down))
    XCTAssertLessThan(bottom, text.lineCount - 1)
    XCTAssertEqual(opened.surface.caretLocation, text.lineStart(bottom) + 5, "下端の行のポインタの桁")
    var lastVisible = false
    for _ in 0..<50 where !lastVisible {
      frames(pointer, 1, clock: &clock)
      let (first, visible) = opened.surface.viewportLines
      lastVisible = Int((first + visible - 0.01).rounded(.down)) >= text.lineCount - 1
    }
    XCTAssertTrue(lastVisible)
    XCTAssertEqual(opened.surface.caretLocation, text.length, "最終行が見えればその行末")
    try mouse(opened, .leftMouseUp, at: CGPoint(x: x, y: 400 + config.lineHeight))
  }

  func testAutoscrollStopsAtTheBottomEndAndSelectsToTheEnd() throws {
    let opened = try open((0..<30).map { "row \($0) text" }.joined(separator: "\n"))
    _ = host(opened, size: CGSize(width: 600, height: 400))
    let config = opened.surface.config
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    try mouse(opened, .leftMouseDown, at: point(opened, row: 2, column: 4))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 200, y: 400 + 4 * config.lineHeight))
    frames(pointer, 20, clock: &clock)
    let (at, limits) = opened.surface.placed.scroll.peek(at: 0)
    XCTAssertEqual(at.y, limits.maximum.y, accuracy: 0.5, "最終行を最上段まで送って止まる")
    XCTAssertEqual(opened.surface.viewportLines.first, 29, accuracy: 0.5)
    XCTAssertEqual(NSMaxRange(opened.surface.selectedRange), opened.document.text.length, "終わりまで")
    try mouse(opened, .leftMouseUp, at: CGPoint(x: 200, y: 400 + 4 * config.lineHeight))
  }

  func testGutterDragBelowTheTextAutoscrollsByLines() throws {
    let opened = try open((0..<500).map { "row \($0)" }.joined(separator: "\n"))
    _ = host(opened, size: CGSize(width: 600, height: 400))
    let config = opened.surface.config
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    try mouse(opened, .leftMouseDown, at: CGPoint(x: 8, y: point(opened, row: 1, column: 0).y))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 8, y: 400 + config.lineHeight))
    XCTAssertTrue(pointer.isAutoscrolling)
    frames(pointer, 3, clock: &clock)
    XCTAssertGreaterThan(position(opened).y, 0)
    let text = opened.document.text
    let (first, visible) = opened.surface.viewportLines
    let bottom = Int((first + visible - 0.01).rounded(.down))
    XCTAssertEqual(
      opened.surface.selectedRange,
      NSRange(location: text.lineStart(1), length: text.lineStart(bottom + 1) - text.lineStart(1)),
      "押した行の行頭から、下端の行の改行まで")
    try mouse(opened, .leftMouseUp, at: CGPoint(x: 8, y: 400 + config.lineHeight))
  }

  func testDraggingAboveTheTextReachesTheLineStart() throws {
    let opened = try open((0..<500).map { "row \($0) text" }.joined(separator: "\n"))
    _ = host(opened, size: CGSize(width: 600, height: 400))
    opened.surface.scroll(toFirstLine: 3)
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    try mouse(opened, .leftMouseDown, at: point(opened, row: 5, column: 4))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 300, y: -20))
    frames(pointer, 10, clock: &clock)
    XCTAssertEqual(position(opened).y, 0, "上端で止まる")
    XCTAssertEqual(opened.surface.selectedRange.location, 0, "先頭の行の行頭まで選ぶ")
    try mouse(opened, .leftMouseUp, at: CGPoint(x: 300, y: -20))
  }

  func testDraggingSidewaysAutoscrollsHorizontally() throws {
    let long = String(repeating: "x", count: 400)
    let opened = try open((0..<20).map { _ in long }.joined(separator: "\n"), wraps: false)
    _ = host(opened, size: CGSize(width: 400, height: 300))
    _ = opened.surface.snapshot()
    nextTurn()
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    let text = opened.document.text
    try mouse(opened, .leftMouseDown, at: point(opened, row: 2, column: 3))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 460, y: point(opened, row: 4, column: 0).y))
    XCTAssertTrue(pointer.isAutoscrolling)
    XCTAssertEqual(opened.surface.caretLocation, NSMaxRange(text.contentRange(ofRow: 4)), "右は行末")
    frames(pointer, 3, clock: &clock)
    let right = position(opened).x
    XCTAssertGreaterThan(right, 0, "右へ送る")
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 8, y: point(opened, row: 1, column: 0).y))
    XCTAssertEqual(opened.surface.caretLocation, text.lineStart(1), "左は行頭")
    frames(pointer, 2, clock: &clock)
    XCTAssertLessThan(position(opened).x, right, "左へ送る")
    try mouse(opened, .leftMouseUp, at: CGPoint(x: 8, y: point(opened, row: 1, column: 0).y))
  }

  func testSidewaysAutoscrollSpeedAndEdges() throws {
    let long = String(repeating: "x", count: 400)
    let opened = try open((0..<20).map { _ in long }.joined(separator: "\n"), wraps: false)
    _ = host(opened, size: CGSize(width: 400, height: 300))
    _ = opened.surface.snapshot()
    nextTurn()
    let config = opened.surface.config
    let area = opened.surface.surfaceLayout.text
    let column = area.minX
    let full = 2 * config.cell
    let step = Double(max(30, area.width / full * 2) * 0.1 * full * 0.5)
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    let y = point(opened, row: 4, column: 0).y
    try mouse(opened, .leftMouseDown, at: point(opened, row: 2, column: 3))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: area.maxX + full, y: y))
    frames(pointer, 2, clock: &clock)
    XCTAssertEqual(position(opened).x, step, accuracy: 0.5, "右")
    frames(pointer, 400, clock: &clock)
    let maximum = opened.surface.placed.scroll.peek(at: 0).limits.maximum.x
    XCTAssertGreaterThan(maximum, 0)
    XCTAssertEqual(position(opened).x, maximum, accuracy: 0.5, "右の端で止まる")
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: column - full, y: y))
    let right = position(opened).x
    frames(pointer, 1, clock: &clock)
    XCTAssertEqual(right - position(opened).x, step, accuracy: 0.5, "左")
    frames(pointer, 400, clock: &clock)
    XCTAssertEqual(position(opened).x, 0, "左の端で止まる")
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 3, column: 5))
    XCTAssertFalse(pointer.isAutoscrolling, "本文の上へ戻れば止まる")
    XCTAssertEqual(opened.surface.caretLocation, opened.document.text.lineStart(3) + 5)
    try mouse(opened, .leftMouseUp, at: point(opened, row: 3, column: 5))
  }

  func testLeavingTheWindowStopsTheAutoscroll() throws {
    let opened = try open((0..<500).map { "row \($0)" }.joined(separator: "\n"))
    let window = host(opened, size: CGSize(width: 600, height: 400))
    let pointer = try pointer(opened)
    var clock: CFTimeInterval = 10
    try mouse(opened, .leftMouseDown, at: point(opened, row: 1, column: 1))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 200, y: 460))
    frames(pointer, 2, clock: &clock)
    let selection = opened.surface.selectedRange
    let scrolled = position(opened)
    window.contentView = nil
    XCTAssertFalse(pointer.isAutoscrolling, "窓から外れれば止まる")
    frames(pointer, 2, clock: &clock)
    XCTAssertEqual(position(opened), scrolled)
    XCTAssertEqual(opened.surface.selectedRange, selection)
  }
}
