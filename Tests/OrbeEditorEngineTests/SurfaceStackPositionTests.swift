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

  /// 見えている先頭より上の区画の高さが変わっても、見えている先頭の行は動かない——列を丸ごと置き直しても、その区画だけを
  /// id で置き直しても（一覧を上へスクロールして、見積もりの空きが差分の中身に替わる）。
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
    // 右端のスクロールバーのつまみは、並びの全体が伸びた分だけ動くので比べない。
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

  /// 上の面の本文が伸びれば、下の面の区画は伸びた行の分だけ下がる——縦の並びに区間・差し込み・畳み・折り返しが無く、本文の
  /// 行の数だけが変わる面でも。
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

  /// 載っている面の本文が伸び、同じ出す前にその面の伸びた先の行へ置いても、位置はまだ出していない本文の高さで決まる範囲に
  /// 収まる。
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

  /// 面を載せ直す取引の中で、面が縦を置く口と並びが横を置く口を呼ぶと、呼んだ順に依らず、どちらも残る（片方がもう片方を
  /// 上書きしない）。
  func testVerticalFromTheSurfaceAndHorizontalFromTheStackSettleInEitherOrder() throws {
    let long = String(repeating: "x", count: 300)
    for surfaceFirst in [true, false] {
      let name = surfaceFirst ? "面が先" : "並びが先"
      let opened = try open(
        (0..<80).map { "let v\($0) = \(long)" }.joined(separator: "\n"), wraps: false)
      // 横の範囲は描画スレッドが組んだ行で測るので、撮影でその場のコマを組ませる。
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

  /// 行で頼んだ縦の位置は、確定のときの縦の並びで決まる——頼んだ後に、同じ取引の中で縦の並びを置き替えても、その行が
  /// 上端に来る（畳んだ行の中の行を頼み、畳みの無い並びに置き替える）。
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

  /// 文書の形の並びで端を越えて引っ張っている間も、面の見えている範囲は端の位置で数える——上端を越えても見えている高さは
  /// 減らず、最後の行の高さより大きく下端を越えても空にならない（並びの位置を範囲に収めてから面と交わらせる）。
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
