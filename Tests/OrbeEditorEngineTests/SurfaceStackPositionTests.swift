import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceStackPositionTests: EngineTestCase {
  private let line = 18.0
  private let topB = 590.0

  private func makeStack(wraps: Bool = true) throws -> Stacked {
    try makeStack(
      a: (0..<30).map { "let a\($0) = \($0)" }.joined(separator: "\n"),
      b: (0..<40).map { "let b\($0) = \($0)" }.joined(separator: "\n"), height: 200, wraps: wraps)
  }

  private func place(_ stack: MetalSurfaceStack, y: Double) {
    stack.place.scroll.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, position: SIMD2(0, y)))
    stack.place.scrollDidAdvance()
  }

  func testViewportIsTheIntersectionWithTheStack() throws {
    let s = try makeStack()
    XCTAssertEqual(s.a.surface.viewport.lines, [0...11])
    XCTAssertEqual(s.b.surface.viewport.visibleLines, 0, "見えていない面の見えている高さは 0")
    place(s.stack, y: 500)
    XCTAssertEqual(s.a.surface.viewport.lines, [27...29], "面の下の部分だけが見えている")
    XCTAssertEqual(s.b.surface.viewport.lines, [0...6], "並びの見えている下端までの行")
    XCTAssertEqual(s.b.surface.scrollPosition.y, 500 - topB, accuracy: 0.001)
  }

  func testRevealInALowerSurfaceMovesTheStack() throws {
    let s = try makeStack()
    let text = s.b.document.text
    s.b.surface.reveal(NSRange(location: text.lineStart(20), length: 0), policy: .minimal)
    s.stack.flush()
    XCTAssertEqual(
      s.stack.position.y, topB + 21 * line - 200, accuracy: 0.001, "区間の行が下端に見える最小限の位置")
    XCTAssertEqual(s.a.surface.viewport, .empty)
    XCTAssertTrue(s.b.surface.viewport.lines.contains { $0.contains(20) })
  }

  func testHeightChangeAboveKeepsTheFirstVisibleLine() throws {
    for (name, update) in [("丸ごと", false), ("id で", true)] {
      let s = try makeStack()
      place(s.stack, y: topB + 2 * line)
      let taller = StackSection(id: "gap", body: .picture(BoxZone(height: 200)))
      if update {
        s.stack.updateSections([taller], layout: StackLayout())
      } else {
        s.stack.setSections(
          [
            StackSection(id: "a", body: .surface(s.a.surface)), taller,
            StackSection(id: "b", body: .surface(s.b.surface)),
          ], layout: StackLayout())
      }
      s.stack.flush()
      XCTAssertEqual(
        s.b.surface.scrollPosition.y, 2 * line, accuracy: 0.001, "\(name): 基準の面の見えている先頭の行は動かない")
      XCTAssertEqual(s.stack.position.y, 540 + 200 + 2 * line, accuracy: 0.001, name)
    }
  }

  func testSurfaceGrowingAboveKeepsTheFirstVisibleLine() throws {
    let s = try makeStack()
    place(s.stack, y: topB + 2 * line)
    let before = try s.stack.pixelShot()
    s.a.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [
        RowInsertion(line: 5, content: .lines([InsertedLine(style: 0), InsertedLine(style: 0)]))
      ]))
    let after = try s.stack.pixelShot()
    let left = { (shot: PixelShot) -> [UInt8] in
      let rowBytes: Int = shot.width * 4
      let leftBytes: Int = shot.width * 2
      return (0..<shot.height).flatMap { (y: Int) -> ArraySlice<UInt8> in
        let start: Int = y * rowBytes
        return shot.bytes[start..<(start + leftBytes)]
      }
    }
    XCTAssertTrue(left(before) == left(after), "画面より上にあって見えていない面が 2 行伸びても、見えている描画は変わらない")
  }

  func testTextGrowingInAnUpperSurfaceMovesTheLowerSectionDown() throws {
    let s = try makeStack(wraps: false)
    try Data((0..<32).map { "let a\($0) = \($0)" }.joined(separator: "\n").utf8).write(
      to: s.a.document.url)
    s.a.document.reconcileWithDisk()
    XCTAssertEqual(s.a.document.text.lineCount, 32, "前提: 本文が 2 行伸びる")
    s.stack.flush()
    XCTAssertEqual(try XCTUnwrap(s.stack.top(of: s.b.surface)), topB + 2 * line, accuracy: 0.001)
  }

  func testRowsChangeInTheAnchorSurfaceKeepItsFirstVisibleLine() throws {
    let s = try makeStack()
    place(s.stack, y: topB + 10 * line)
    s.b.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [
        RowInsertion(line: 3, content: .lines([InsertedLine(style: 0), InsertedLine(style: 0)]))
      ]))
    s.stack.flush()
    XCTAssertEqual(s.b.surface.viewport.top, RowPosition(line: 10), "基準の面の見えている先頭の行は上端のまま")
    XCTAssertEqual(s.stack.position.y, topB + 12 * line, accuracy: 0.001)
  }

  func testRemovedAnchorPutsTheNextSectionAtTheTop() throws {
    let s = try makeStack()
    place(s.stack, y: 560)
    s.stack.setSections(
      [
        StackSection(id: "a", body: .surface(s.a.surface)),
        StackSection(id: "b", body: .surface(s.b.surface)),
      ], layout: StackLayout())
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, 540, accuracy: 0.001, "消えた空きのすぐ後ろの区画の頭を上端に")
    XCTAssertEqual(s.b.surface.scrollPosition.y, 0, accuracy: 0.001)
  }

  func testMovingASurfaceToAnotherSectionClearsBothAnchorsAndTheUncommittedShift() throws {
    let s = try makeStack()
    let (stack, surface) = (s.stack, s.a.surface)
    let zone = BoxZone(height: 18)
    surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 8, content: .zone(zone))]))
    surface.reveal(from: RowPosition(line: 10), to: RowPosition(line: 11), policy: .center)
    stack.flush()
    surface.reveal(from: RowPosition(line: 20), to: RowPosition(line: 21), policy: .center)
    zone.height += 36
    surface.redrawZone(zone)
    XCTAssertEqual(stack.pendingRevealedShift, 36, accuracy: 0.001)
    let destination = stack.shownPosition.y
    stack.setSections(
      [
        StackSection(id: "a", body: .surface(s.b.surface)),
        StackSection(id: "b", body: .surface(surface)),
      ], layout: StackLayout())
    XCTAssertEqual(stack.revealed?.anchor, .top)
    XCTAssertEqual(stack.pendingRevealedShift, 0)
    guard case .destination(let pending) = stack.pendingPosition else {
      return XCTFail("区画の宛先が必要")
    }
    XCTAssertEqual(pending.anchor, .top)
    stack.flush()
    XCTAssertEqual(stack.position.y, destination, accuracy: 0.001)
  }

  func testOppositeResizesClampTheRevealedPositionAtBothEdgesBeforeAndAfterFlush() throws {
    for end in [false, true] {
      let opened = try openForStack(rows(40))
      let surface = opened.surface
      let above = BoxZone(height: 54)
      let below = BoxZone(height: 54)
      surface.setRows(
        SurfaceRows(insertions: [
          RowInsertion(line: 2, content: .zone(above)),
          RowInsertion(line: 39, content: .zone(below)),
        ]))
      let stack = makeSurfaceStack()
      stack.viewStateDidChange(
        size: CGSize(width: 800, height: 360), scale: 2, space: FrameMaterial.defaultSpace,
        visible: false)
      stack.setSections(
        [
          StackSection(id: "file", body: .surface(surface)),
          StackSection(id: "tail", body: .picture(BoxZone(height: 36))),
        ], layout: StackLayout())
      stack.scrollToDocumentEdge(end: end)
      stack.flush()
      let edge = stack.position.y
      let row = end ? 36 : 7
      surface.reveal(from: RowPosition(line: row), to: RowPosition(line: row + 1), policy: .minimal)
      stack.flush()
      XCTAssertEqual(stack.position.y, edge, accuracy: 0.001)
      let dy = end ? 36.0 : -36.0
      transactMetalTextSurfaces {
        above.height += CGFloat(dy)
        below.height -= CGFloat(dy)
        surface.redrawZone(above)
        surface.redrawZone(below)
      }
      XCTAssertEqual(stack.limits(), stack.committedLimits)
      XCTAssertEqual(stack.pendingRevealedShift, dy, accuracy: 0.001)
      XCTAssertEqual(stack.shownPosition.y, edge, accuracy: 0.001)
      stack.flush()
      XCTAssertEqual(stack.position.y, edge, accuracy: 0.001)
      above.height += 36
      surface.redrawZone(above)
      XCTAssertEqual(stack.shownPosition.y, edge + 36, accuracy: 0.001)
      stack.flush()
      XCTAssertEqual(stack.position.y, edge + 36, accuracy: 0.001)
      stack.adjustScroll(by: -18)
      above.height += 36
      surface.redrawZone(above)
      XCTAssertEqual(stack.shownPosition.y, edge + 54, accuracy: 0.001)
      stack.flush()
      XCTAssertEqual(stack.position.y, edge + 54, accuracy: 0.001)
    }
  }

  func testPlacingBelowTheUnflushedTextOfAMountedSurfaceKeepsThePosition() throws {
    let s = try makeStack()
    try Data((0..<200).map { "let b\($0) = \($0)" }.joined(separator: "\n").utf8).write(
      to: s.b.document.url)
    s.b.document.reconcileWithDisk()
    XCTAssertEqual(s.b.document.text.lineCount, 200, "前提: 本文が伸びる")
    s.b.surface.scroll(toFirstLine: 150)
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, topB + 150 * line, accuracy: 0.001)
    XCTAssertEqual(s.b.surface.scrollPosition.y, 150 * line, accuracy: 0.001)
  }

  func testVerticalFromTheSurfaceAndHorizontalFromTheStackSettleInEitherOrder() throws {
    let long = String(repeating: "x", count: 300)
    for surfaceFirst in [true, false] {
      let name = surfaceFirst ? "面が先" : "並びが先"
      let opened = try open(
        (0..<80).map { "let v\($0) = \(long)" }.joined(separator: "\n"), wraps: false)
      let deadline = Date().addingTimeInterval(10)
      while opened.surface.scrollState().limits.maximum.x <= 400, Date() < deadline {
        _ = opened.surface.snapshot()
      }
      XCTAssertGreaterThan(
        opened.surface.scrollState().limits.maximum.x, 400, "\(name): 前提: 長い行を測る")
      opened.stack.setSections([], layout: StackLayout())
      opened.stack.flush()
      transactMetalTextSurfaces {
        opened.stack.setSections(
          [StackSection(id: 0, body: .surface(opened.surface))], layout: StackLayout())
        if surfaceFirst {
          opened.surface.scroll(to: RowPosition(line: 30))
          opened.stack.scroll(toX: 400)
        } else {
          opened.stack.scroll(toX: 400)
          opened.surface.scroll(to: RowPosition(line: 30))
        }
      }
      opened.stack.flush()
      XCTAssertEqual(opened.surface.viewport.top, RowPosition(line: 30), "\(name): 縦は面が置いた行")
      XCTAssertEqual(opened.stack.horizontalPosition, 400, "\(name): 横は並びが置いた位置")
    }
  }

  func testARowPositionSettlesOnTheRowsAtTheEndOfTheTransaction() throws {
    let target = RowPosition(line: 45)
    let presentation = SurfacePresentation(showsMinimap: false)
    let opened = try open(rows(80))
    opened.surface.setPresentation(presentation, rows: SurfaceRows(folds: [10..<70]))
    opened.stack.flush()
    transactMetalTextSurfaces {
      opened.surface.scroll(to: target)
      opened.surface.setPresentation(presentation, rows: SurfaceRows())
    }
    opened.stack.flush()
    XCTAssertEqual(opened.surface.viewport.top, target, "頼んだ行が上端")
  }

  func testTheViewportCountsAtTheEdgeWhileADocumentIsPulledPastIt() throws {
    for (name, atEnd, pull) in [("上端", false, 2000.0), ("下端", true, -2000.0)] {
      let opened = try open(rows(50), size: CGSize(width: 400, height: 184))
      let surface = opened.surface
      if atEnd { surface.scroll(toFirstLine: surface.contentLines) }
      surface.flush()
      let atEdge = surface.viewport
      let now = CACurrentMediaTime()
      surface.placed.scroll(ScrollInput(timestamp: now, delta: .zero, precise: true, phase: .began))
      surface.placed.scroll(
        ScrollInput(timestamp: now + 0.01, delta: SIMD2(0, pull), precise: true, phase: .changed))
      let shown = opened.stack.place.scroll.peek(at: now + 0.01)
      let past = atEnd ? shown.position.y - shown.limits.maximum.y : -shown.position.y
      XCTAssertGreaterThan(past, line, "\(name): 前提: 端を 1 行より大きく越えて引っ張っている")
      XCTAssertEqual(surface.viewport, atEdge, "\(name): 見えている範囲は端の位置のまま")
    }
  }
}
