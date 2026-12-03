import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びの位置——載っている面の位置と見えている範囲、面が頼む「見せる」、量で動かすキー、見えている先頭を保つずらし。
/// 並びは、30 行の面（高さ 540）・高さ 50 の空き・40 行の面（上端 590、高さ 720）で、見えている高さは 200。
@MainActor
final class SurfaceStackPositionTests: EngineTestCase {
  private let line = 18.0
  private let topB = 590.0

  private func makeStack() throws -> Stacked {
    try makeStack(
      a: (0..<30).map { "let a\($0) = \($0)" }.joined(separator: "\n"),
      b: (0..<40).map { "let b\($0) = \($0)" }.joined(separator: "\n"), height: 200)
  }

  private func place(_ stack: MetalSurfaceStack, y: Double) {
    stack.place.scroll.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, position: SIMD2(0, y)))
    for surface in stack.mounted { surface.refreshViewport() }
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

  func testScrollKeysMoveTheStackFromAnySurface() throws {
    let s = try makeStack()
    s.b.surface.scrollPages(1)
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, 200 - line, accuracy: 0.001, "画面の外の面のキーでも、並びの今の位置から送る")
    s.a.surface.scrollToDocumentEdge(end: true)
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, topB + 40 * line - 200, accuracy: 0.001, "End は全体の終わりを下端に")
    s.b.surface.scrollToDocumentEdge(end: false)
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, 0, accuracy: 0.001)
  }

  func testHeightChangeAboveKeepsTheFirstVisibleLine() throws {
    let s = try makeStack()
    place(s.stack, y: topB + 2 * line)
    s.stack.setSections([
      StackSection(id: "a", body: .surface(s.a.surface)),
      StackSection(id: "gap2", body: .space(estimatedHeight: 200)),
      StackSection(id: "b", body: .surface(s.b.surface)),
    ])
    s.stack.flush()
    XCTAssertEqual(s.b.surface.scrollPosition.y, 2 * line, accuracy: 0.001, "基準の面の見えている先頭の行は動かない")
    XCTAssertEqual(s.stack.position.y, 540 + 200 + 2 * line, accuracy: 0.001)
  }

  func testSurfaceGrowingAboveKeepsTheFirstVisibleLine() throws {
    let s = try makeStack()
    place(s.stack, y: topB + 2 * line)
    s.a.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [
        RowInsertion(line: 5, content: .lines([InsertedLine(style: 0), InsertedLine(style: 0)]))
      ]))
    s.stack.flush()
    XCTAssertEqual(s.b.surface.scrollPosition.y, 2 * line, accuracy: 0.001, "上の面が 2 行伸びても動かない")
    XCTAssertEqual(s.stack.position.y, topB + 4 * line, accuracy: 0.001)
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
    s.stack.setSections([
      StackSection(id: "a", body: .surface(s.a.surface)),
      StackSection(id: "b", body: .surface(s.b.surface)),
    ])
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, 540, accuracy: 0.001, "消えた空きのすぐ後ろの区画の頭を上端に")
    XCTAssertEqual(s.b.surface.scrollPosition.y, 0, accuracy: 0.001)
  }
}
