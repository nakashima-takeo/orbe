import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceOverviewMarksTests: EngineTestCase {
  private static let white = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)

  private var style: TextSurfaceStyle {
    var style = EngineTestCase.style()
    style.overview.scrollbar.added = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    style.overview.scrollbar.findMatch = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    style.overview.scrollbar.wordOccurrence = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    style.overview.scrollbar.caret = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    return style
  }

  func testRulerMarksGitFindWordAndTheCaretInTheirLanes() throws {
    let lines = (0..<40).map { "line \($0)\n" }.joined()
    let opened = try open(
      lines, size: CGSize(width: 800, height: 400), style: style, waitForColors: false)
    opened.document.baseline = lines.replacingOccurrences(of: "line 5\n", with: "")
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    let rope = opened.document.text
    opened.surface.setHighlights(
      [NSRange(location: rope.lineStart(20), length: 4)], for: .findMatch)
    opened.surface.setHighlights(
      [NSRange(location: rope.lineStart(25), length: 4)], for: .wordOccurrence)
    opened.surface.selectedRange = NSRange(location: rope.lineStart(30), length: 0)
    let shot = try pixelShot(opened)
    let bar = opened.surface.surfaceLayout.verticalScrollbar
    let ruler = OverviewRuler(
      contentLines: CGFloat(rope.lineCount), visibleLines: opened.surface.viewportLines.visible,
      height: bar.height, scale: 2)
    let at = { (lane: OverviewRuler.Lane, span: OverviewRuler.Span) -> [Int] in
      let x = OverviewRuler.lane(lane, width: bar.width, scale: 2)
      return shot.rgb(
        bar.minX + CGFloat(2 * x.x + x.width) / 4, bar.minY + CGFloat(span.y1 + span.y2) / 4)
    }
    let row = { (row: Int) in ruler.spans([CGFloat(row)..<CGFloat(row + 1)])[0] }
    XCTAssertEqual(at(.left, row(5)), [0, 255, 0], "追加は左のレーン")
    XCTAssertEqual(at(.center, row(5)), [0, 0, 0])
    XCTAssertEqual(at(.center, row(20)), [255, 0, 0], "検索の一致は中央のレーン")
    XCTAssertEqual(at(.left, row(20)), [0, 0, 0])
    XCTAssertEqual(at(.center, row(25)), [0, 0, 255], "語の出現は中央のレーン")
    let caret = ruler.caret(at: 30)
    XCTAssertEqual(at(.left, caret), [255, 255, 255], "キャレットは全幅")
    XCTAssertEqual(at(.center, caret), [255, 255, 255])
    XCTAssertEqual(at(.left, row(10)), [0, 0, 0], "印の無い行")
  }

  func testASurfaceWithoutTheMarkColumnShowsNoGitMarksOnTheRuler() throws {
    let lines = (0..<40).map { "line \($0)\n" }.joined()
    let opened = try open(
      lines, size: CGSize(width: 800, height: 400), style: style, waitForColors: false)
    var presentation = SurfacePresentation.code
    presentation.showsMarks = false
    opened.surface.setPresentation(presentation, rows: SurfaceRows())
    opened.document.baseline = lines.replacingOccurrences(of: "line 5\n", with: "")
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    let shot = try pixelShot(opened)
    let bar = opened.surface.surfaceLayout.verticalScrollbar
    let ruler = OverviewRuler(
      contentLines: CGFloat(opened.document.text.lineCount),
      visibleLines: opened.surface.viewportLines.visible, height: bar.height, scale: 2)
    let span = ruler.spans([5..<6])[0]
    let x = OverviewRuler.lane(.left, width: bar.width, scale: 2)
    XCTAssertEqual(
      shot.rgb(
        bar.minX + CGFloat(2 * x.x + x.width) / 4, bar.minY + CGFloat(span.y1 + span.y2) / 4),
      [0, 0, 0], "追加の行に印が出ない")
  }

  func testTheTopShadowShowsOnlyWhileTheFirstLineIsHidden() throws {
    let opened = try open(
      (0..<200).map { "row \($0)\n" }.joined(), size: CGSize(width: 800, height: 400))
    let x = opened.surface.surfaceLayout.text.minX + 20
    XCTAssertEqual(
      try pixelShot(opened, background: Self.white).rgb(x, 0.25), [255, 255, 255], "先頭が見えていれば無い")
    opened.surface.scroll(toFirstLine: 10)
    let scrolled = try pixelShot(opened, background: Self.white).rgb(x, 0.25)
    XCTAssertLessThan(scrolled[0], 200, "先頭が隠れていれば出る: \(scrolled)")
  }

  func testTheMinimapShadowShowsOnlyWhileTheTextContinuesToTheRight() throws {
    var style = EngineTestCase.style()
    style.overview.minimapShadow = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    let opened = try open(
      String(repeating: "x", count: 400) + String(repeating: "\n", count: 60),
      size: CGSize(width: 800, height: 400), style: style, wraps: false)
    _ = opened.surface.snapshot()
    pumpMain(until: { opened.surface.clipsRight }, "前提: 長い行の長さを測った")
    let edge = opened.surface.surfaceLayout.minimap.minX
    let y: CGFloat = 200
    let shot = try pixelShot(opened, background: Self.white)
    let outside = shot.rgb(edge - 7, y)
    XCTAssertLessThan(outside[0], 200, "帯の外側に影: \(outside)")
    XCTAssertEqual(shot.rgb(edge - 3, y), [255, 255, 255], "帯の中には描かない")
    XCTAssertEqual(shot.rgb(edge + 0.5, y), [255, 255, 255], "ミニマップに掛けない")
    opened.surface.scroll(toX: opened.surface.scrollState().limits.maximum.x)
    XCTAssertFalse(opened.surface.clipsRight, "前提: 右端まで送った")
    XCTAssertEqual(
      try pixelShot(opened, background: Self.white).rgb(edge - 7, y), [255, 255, 255],
      "右に続かなければ無い")
  }

  func testEveryCursorGetsACaretMark() throws {
    let opened = try open(
      (0..<200).map { "line \($0)\n" }.joined(), size: CGSize(width: 800, height: 400),
      style: style)
    let rope = opened.document.text
    let surface = opened.surface
    let bar = surface.surfaceLayout.verticalScrollbar
    let ruler = OverviewRuler(
      contentLines: CGFloat(rope.lineCount), visibleLines: surface.viewportLines.visible,
      height: bar.height,
      scale: 2)
    surface.inputScope {
      surface.editor.select(
        CursorList(Cursor(rope.lineStart(40)), others: [Cursor(rope.lineStart(160))]),
        reveal: .none)
    }
    let shot = try pixelShot(opened)
    let marked = { (row: Int) -> Bool in
      let span = ruler.caret(at: CGFloat(row))
      return shot.rgb(bar.midX, bar.minY + CGFloat(span.y1 + span.y2) / 4) == [255, 255, 255]
    }
    XCTAssertTrue(marked(40), "主")
    XCTAssertTrue(marked(160), "他のカーソル")
    XCTAssertFalse(marked(100))
  }

  func testTheCaretMarkFollowsTheTextAfterAReplacement() throws {
    let lines = Array(repeating: "xxxxxxxx", count: 200)
    let opened = try open(
      lines.joined(separator: "\n"), size: CGSize(width: 800, height: 400), style: style,
      wraps: false)
    let surface = opened.surface
    let bar = surface.surfaceLayout.verticalScrollbar
    let caret = opened.document.text.lineStart(150)
    surface.selectedRange = NSRange(location: caret, length: 0)
    let ruler = OverviewRuler(
      contentLines: 200, visibleLines: surface.viewportLines.visible, height: bar.height, scale: 2)
    let marked = { (row: Int) throws -> Bool in
      let span = ruler.caret(at: CGFloat(row))
      return try self.pixelShot(opened).rgb(bar.midX, bar.minY + CGFloat(span.y1 + span.y2) / 4)
        == [255, 255, 255]
    }
    XCTAssertTrue(try marked(150), "前提")
    var longer = lines
    longer[0] = String(repeating: "y", count: 900)
    surface.replaceAll(with: longer.joined(separator: "\n"))
    let row = opened.document.text.row(containing: surface.caretLocation)
    XCTAssertEqual(opened.document.text.lineCount, 200, "前提: 行の数は同じ")
    XCTAssertLessThan(row, 100, "前提: キャレットの行が変わった")
    XCTAssertTrue(try marked(row), "今の行に出る")
    XCTAssertFalse(try marked(150), "前の行には残らない")
  }

  func testTheCaretMarkFollowsTheMovingEndOfTheSelection() throws {
    let opened = try open(
      (0..<200).map { "line \($0)\n" }.joined(), size: CGSize(width: 800, height: 400),
      style: style)
    let rope = opened.document.text
    let surface = opened.surface
    let bar = surface.surfaceLayout.verticalScrollbar
    let ruler = OverviewRuler(
      contentLines: CGFloat(rope.lineCount), visibleLines: surface.viewportLines.visible,
      height: bar.height,
      scale: 2)
    let marked = { (row: Int) throws -> Bool in
      let span = ruler.caret(at: CGFloat(row))
      return try self.pixelShot(opened).rgb(bar.midX, bar.minY + CGFloat(span.y1 + span.y2) / 4)
        == [255, 255, 255]
    }
    surface.selectedRange = NSRange(
      location: rope.lineStart(60), length: rope.lineStart(140) - rope.lineStart(60))
    XCTAssertTrue(try marked(140), "後ろへ伸ばした選択は終わりの行")
    XCTAssertFalse(try marked(60))
    surface.selectedRange = NSRange(location: rope.lineStart(140), length: 0)
    for _ in 0..<80 {
      surface.placed.view.doCommand(
        by: #selector(NSStandardKeyBindingResponding.moveUpAndModifySelection(_:)))
    }
    XCTAssertEqual(
      surface.selectedRange,
      NSRange(location: rope.lineStart(60), length: rope.lineStart(140) - rope.lineStart(60)),
      "前提: 前へ伸ばした")
    XCTAssertTrue(try marked(60), "前へ伸ばした選択は先頭の行")
    XCTAssertFalse(try marked(140))
  }

  func testMarksMoveDownWithTheRowsInsertedAboveThem() throws {
    let opened = try open(
      (0..<200).map { "line \($0)\n" }.joined(), size: CGSize(width: 800, height: 400),
      style: style)
    let surface = opened.surface
    surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    let rope = opened.document.text
    surface.setHighlights([NSRange(location: rope.lineStart(100), length: 4)], for: .findMatch)
    surface.selectedRange = NSRange(location: rope.lineStart(150), length: 0)
    let bar = surface.surfaceLayout.verticalScrollbar
    let ruler = {
      OverviewRuler(
        contentLines: CGFloat(surface.rows.contentLines(lineCount: rope.lineCount)),
        visibleLines: surface.viewportLines.visible, height: bar.height, scale: 2)
    }
    let lane = OverviewRuler.lane(.center, width: bar.width, scale: 2)
    let find = { (unit: Double) -> CGPoint in
      let span = ruler().spans([CGFloat(unit)..<CGFloat(unit + 1)])[0]
      return CGPoint(
        x: bar.minX + CGFloat(2 * lane.x + lane.width) / 4,
        y: bar.minY + CGFloat(span.y1 + span.y2) / 4)
    }
    let caret = { (unit: Double) -> CGPoint in
      let span = ruler().caret(at: CGFloat(unit))
      return CGPoint(x: bar.midX, y: bar.minY + CGFloat(span.y1 + span.y2) / 4)
    }
    let before = (find: find(100), caret: caret(150))
    var shot = try pixelShot(opened)
    XCTAssertEqual(shot.rgb(before.find.x, before.find.y), [255, 0, 0], "前提: 一致の印")
    XCTAssertEqual(shot.rgb(before.caret.x, before.caret.y), [255, 255, 255], "前提: キャレットの印")
    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(
            line: 20, content: .lines((0..<60).map { _ in InsertedLine() }))
        ]))
    shot = try pixelShot(opened)
    let moved = (
      find: find(surface.rows.unit(ofLine: 100)), caret: caret(surface.rows.unit(ofLine: 150))
    )
    XCTAssertEqual(shot.rgb(moved.find.x, moved.find.y), [255, 0, 0], "一致の印は差し込みの分下")
    XCTAssertEqual(shot.rgb(moved.caret.x, moved.caret.y), [255, 255, 255], "キャレットの印も")
    XCTAssertNotEqual(shot.rgb(before.caret.x, before.caret.y), [255, 255, 255], "前の位置には残らない")
  }

  func testTheRulerHasABorderOnItsLeftAndTopEdges() throws {
    var style = EngineTestCase.style()
    style.overview.scrollbar.border = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
    let opened = try open(
      (0..<200).map { "line \($0)\n" }.joined(), size: CGSize(width: 800, height: 400),
      style: style)
    opened.surface.selectedRange = NSRange(location: opened.document.text.lineStart(100), length: 0)
    let shot = try pixelShot(opened)
    let bar = opened.surface.surfaceLayout.verticalScrollbar
    XCTAssertEqual(shot.rgb(bar.minX + 0.25, 100), [255, 0, 255], "左端の縁")
    XCTAssertEqual(shot.rgb(bar.minX + 0.75, 100), [0, 0, 0], "縁は 1 デバイス px")
    XCTAssertEqual(shot.rgb(bar.midX, 0.25), [255, 0, 255], "上端の縁")
    XCTAssertEqual(shot.rgb(bar.midX, 0.75), [0, 0, 0])
  }

  func testARulerMarkOnAWrappedLineSitsAtItsSegment() throws {
    let line = (0..<600).map { "w\($0)" }.joined(separator: " ")
    let opened = try open(
      line + "\n", size: CGSize(width: 800, height: 400), style: style, waitForColors: false)
    let rows = opened.surface.rows
    let segments = rows.segments(ofLine: 0)
    let match = (line as NSString).range(of: "w500")
    let segment = rows.segment(ofColumn: match.location, line: 0)
    XCTAssertGreaterThan(segment, segments / 2, "前提: 後ろの段")
    opened.surface.setHighlights([match], for: .findMatch)
    let shot = try pixelShot(opened)
    let bar = opened.surface.surfaceLayout.verticalScrollbar
    let ruler = OverviewRuler(
      contentLines: CGFloat(rows.contentLines(lineCount: opened.document.text.lineCount)),
      visibleLines: opened.surface.viewportLines.visible, height: bar.height, scale: 2)
    let lane = OverviewRuler.lane(.center, width: bar.width, scale: 2)
    let at = { (span: OverviewRuler.Span) -> [Int] in
      shot.rgb(
        bar.minX + CGFloat(2 * lane.x + lane.width) / 4, bar.minY + CGFloat(span.y1 + span.y2) / 4)
    }
    let unit = CGFloat(segment)
    XCTAssertEqual(at(ruler.spans([unit..<unit + 1])[0]), [255, 0, 0], "一致の段の高さ")
    XCTAssertEqual(at(ruler.spans([0..<1])[0]), [0, 0, 0], "文書の行の頭の高さには無い")
  }
}
