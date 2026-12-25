import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfacePairTests {
  private func assertAligned(
    _ a: Opened, _ b: Opened, after line: Int, _ message: String, file: StaticString = #filePath,
    lineNumber: UInt = #line
  ) {
    a.surface.flush()
    XCTAssertEqual(
      a.surface.material.read().rows.y(ofLine: line),
      b.surface.material.read().rows.y(ofLine: line),
      message, file: file, line: lineNumber)
  }

  func testTheGapFollowsThePartnersZoneInTheSameFlush() throws {
    let body = text(Array(repeating: 5, count: 40))
    let (a, b) = try pair(body, body)
    let field = ZoneTextField(id: "reply", style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: "左のスレッドの本文。", field: field)
    thread.surface = a.surface
    b.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 10, content: .gap(thread))]))
    a.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 10, content: .zone(thread))]))
    XCTAssertGreaterThan(a.surface.rows.heights[0], 0, "前提: 絵の差し込みに高さがある")
    assertAligned(a, b, after: 11, "後から置いた絵の高さに揃う")

    let before = a.surface.rows.heights[0]
    try XCTUnwrap(stacks.last).keySurface = a.surface
    a.surface.focus(field)
    a.surface.placed.view.insertNewline(nil)
    XCTAssertGreaterThan(a.surface.rows.heights[0], before, "前提: 入力欄が伸びた")
    assertAligned(a, b, after: 11, "入力欄が伸びる")

    thread.comment = String(repeating: "幅が狭いと折り返す本文。", count: 6)
    a.surface.redrawZone(thread)
    assertAligned(a, b, after: 11, "描き直し")

    a.surface.setRows(SurfaceRows())
    a.surface.flush()
    XCTAssertEqual(b.surface.drawn.rows.heights, [0], "相手の面から外れれば 0")
  }

  func testAGapChangeKeepsTheFirstVisibleLineOnBothSurfaces() throws {
    let body = text(Array(repeating: 5, count: 80))
    let (a, b) = try pair(body, body)
    let box = BoxZone(height: 30)
    a.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 10, content: .zone(box))]))
    b.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 10, content: .gap(box))]))
    b.surface.scroll(to: RowPosition(line: 50))
    b.surface.flush()
    XCTAssertEqual(a.surface.viewport.top, RowPosition(line: 50), "前提: 行 50 を読んでいる")

    box.height = 90
    a.surface.redrawZone(box)
    a.surface.flush()
    XCTAssertEqual(a.surface.viewport.top, RowPosition(line: 50))
    XCTAssertEqual(b.surface.viewport.top, RowPosition(line: 50))
  }

  func testTheGapTakesThePartnersZoneHeightWhenThePairJoins() throws {
    let body = text(Array(repeating: 5, count: 40))
    let a = try open(body, size: size)
    let b = try open(body, size: size)
    let box = BoxZone(height: 45)
    a.surface.setPresentation(
      side, rows: SurfaceRows(insertions: [RowInsertion(line: 10, content: .zone(box))]))
    b.surface.setPresentation(
      side, rows: SurfaceRows(insertions: [RowInsertion(line: 10, content: .gap(box))]))
    XCTAssertEqual(b.surface.drawn.rows.heights, [0], "前提: 相手が無い間は 0")

    stacks.append(stackPair(a.surface, b.surface, size: size))
    XCTAssertEqual(b.surface.drawn.rows.heights, [45])
  }

  func testThreadsOnBothSidesOfOneBoundaryStayAligned() throws {
    let body = text(Array(repeating: 5, count: 40))
    let (a, b) = try pair(body, body)
    let left = BoxZone(height: 40)
    let right = BoxZone(height: 25)
    a.surface.setRows(
      SurfaceRows(insertions: [
        RowInsertion(line: 10, content: .zone(left)), RowInsertion(line: 10, content: .gap(right)),
      ]))
    b.surface.setRows(
      SurfaceRows(insertions: [
        RowInsertion(line: 10, content: .gap(left)), RowInsertion(line: 10, content: .zone(right)),
      ]))
    a.surface.flush()
    XCTAssertEqual(a.surface.drawn.rows.heights, [40, 25])
    XCTAssertEqual(b.surface.drawn.rows.heights, [40, 25])

    right.height = 70
    b.surface.redrawZone(right)
    a.surface.flush()
    XCTAssertEqual(a.surface.drawn.rows.heights, [40, 70])
    assertAligned(a, b, after: 11, "右の高さが変わっても揃う")
  }

  func testTheGapIsNotSelectable() throws {
    let body = text(Array(repeating: 5, count: 20))
    let (a, b) = try pair(body, body)
    let box = BoxZone(height: 60)
    a.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 4, content: .zone(box))]))
    b.surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 4, content: .gap(box))]))
    a.surface.flush()
    let surface = b.surface
    let y = surface.config.topInset + CGFloat(surface.rows.top(ofBlock: 0)) + 30
    let point = CGPoint(x: surface.surfaceLayout.text.minX + 20, y: y)
    let hit = try XCTUnwrap(surface.hit(point))
    XCTAssertEqual(hit.offset, b.document.text.lineStart(4))
    XCTAssertFalse(hit.onLine, "文書の行の上ではない")
    guard case .body = surface.target(at: point) else {
      return XCTFail("空きは、本文の中で何も無い所と同じ扱い")
    }
  }
}
