import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceWrapTests {
  private var words: String {
    (0..<40).map { "word\($0)" }.joined(separator: " ") + "\nshort\n"
  }

  func testDocumentLineOperationsWorkOnTheWholeLineFromAContinuationSegment() throws {
    let opened = try opened(words)
    let wrap = try wrap(opened)
    let text = opened.document.text
    let line = NSRange(location: 0, length: text.lineStart(1))
    try click(opened, row: 2, column: 3, clicks: 3)
    XCTAssertEqual(opened.surface.selectedRange, line, "トリプルクリックは文書の行を改行まで選ぶ")
    let gutter = CGPoint(x: 8, y: point(opened, row: 2, column: 0).y)
    try mouse(opened, .leftMouseDown, at: gutter)
    try mouse(opened, .leftMouseUp, at: gutter)
    XCTAssertEqual(opened.surface.selectedRange, line, "続きの段の横の行番号の列を押すと、文書の行を選ぶ")
    opened.surface.selectedRange = NSRange(location: wrap.column(ofSegment: 1) + 2, length: 0)
    try key(opened, "e", .control, keyCode: 14)
    XCTAssertEqual(
      opened.surface.caretLocation, NSMaxRange(text.contentRange(ofRow: 0)), "⌃E は文書の行末")
    try key(opened, "a", .control, keyCode: 0)
    XCTAssertEqual(opened.surface.caretLocation, 0, "⌃A は文書の行の 1 列目")
  }

  func testSelectingWithTheMouseFollowsTheCharactersOfEachSegment() throws {
    let opened = try opened(words)
    let wrap = try wrap(opened)
    let text = opened.document.text
    let second = wrap.column(ofSegment: 1)
    try click(opened, row: 1, column: 1, clicks: 2)
    let word =
      (text.substring(NSRange(location: second, length: wrap.column(ofSegment: 2) - second))
      as NSString).range(of: " ").location
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: second, length: word), "2 段目の頭の語")
    try mouse(opened, .leftMouseDown, at: point(opened, row: 0, column: 2))
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 1, column: 3))
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 2, length: second + 3 - 2))
    let right = CGPoint(
      x: opened.surface.surfaceLayout.text.maxX + 40, y: point(opened, row: 1, column: 0).y)
    try mouse(opened, .leftMouseDragged, at: right)
    try mouse(opened, .leftMouseUp, at: right)
    XCTAssertEqual(
      NSMaxRange(opened.surface.selectedRange), wrap.column(ofSegment: 2), "右の外は、その段の終わりまで")
    XCTAssertEqual(opened.surface.scrollPosition.x, 0, "横にはスクロールしない")
  }

  func testDownKeepsTheDrawnPositionAcrossTheContinuationIndent() throws {
    let indent = "        "
    let opened = try opened(indent + (0..<40).map { "w\($0)" }.joined(separator: " ") + "\n")
    let wrap = try wrap(opened)
    XCTAssertEqual(
      CGFloat(wrap.indent), 8 * opened.surface.config.cell, accuracy: 0.01, "前提: 8 桁の字下げ")
    opened.surface.selectedRange = NSRange(location: indent.utf16.count + 3, length: 0)
    try key(opened, String(UnicodeScalar(NSDownArrowFunctionKey)!), keyCode: 125)
    XCTAssertEqual(
      opened.surface.caretLocation, wrap.column(ofSegment: 1) + 3, "字下げの分を引いた桁ではなく、同じ x の字")
  }

  func testTheMarkedRectSitsOnTheSegmentWhereTheMarkedTextStarts() throws {
    let opened = try opened(words)
    let window = host(opened, size: CGSize(width: 420, height: 300))
    fakeInputMethod(opened)
    let wrap = try wrap(opened)
    opened.surface.selectedRange = NSRange(location: wrap.column(ofSegment: 2) - 2, length: 0)
    replay([.mark("かなかなかなかな")], on: opened)
    let client = opened.surface.placed.view
    let marked = client.markedRange()
    let rows = opened.surface.rows
    let segment = rows.segment(ofColumn: marked.location, line: 0)
    XCTAssertEqual(segment, 1, "前提: 未確定の先頭は 2 段目")
    XCTAssertGreaterThan(
      rows.segment(ofColumn: NSMaxRange(marked) - 1, line: 0), segment, "前提: 未確定は段をまたぐ")
    let next = try XCTUnwrap(rows.wrap(ofLine: 0)).column(ofSegment: segment + 1)
    func rect(_ range: NSRange) -> (rect: NSRect, actual: NSRange) {
      var actual = NSRange(location: NSNotFound, length: 0)
      let screen = client.firstRect(forCharacterRange: range, actualRange: &actual)
      return (client.convert(window.convertFromScreen(screen), from: nil), actual)
    }
    let whole = rect(marked)
    XCTAssertEqual(
      whole.rect.midY, point(opened, row: 1, column: 0).y, accuracy: 0.5, "2 段目の縦の中央")
    XCTAssertEqual(whole.rect.height, opened.surface.config.lineHeight, accuracy: 0.5, "1 段の高さ")
    XCTAssertEqual(
      whole.actual, NSRange(location: marked.location, length: next - marked.location),
      "2 段目の終わりで切る")
    XCTAssertGreaterThan(whole.rect.width, 0)
    let head = rect(NSRange(location: next, length: 2))
    XCTAssertEqual(
      head.rect.midY, point(opened, row: 2, column: 0).y, accuracy: 0.5, "次の段の頭からの文節は 3 段目")
    XCTAssertGreaterThan(head.rect.width, 0, "次の段の頭からの文節の幅")
    XCTAssertLessThan(head.rect.minX, point(opened, row: 2, column: 1).x, "次の段の頭から")
  }

  func testTheRectsOfACaretAtASegmentEndSitWhereTheCaretIsDrawn() throws {
    let opened = try opened(words)
    let window = host(opened, size: CGSize(width: 420, height: 300))
    let wrap = try wrap(opened)
    opened.surface.selectedRange = NSRange(location: 2, length: 0)
    opened.surface.editor.perform(.move(.end, extending: false))
    XCTAssertEqual(opened.surface.caretLocation, wrap.column(ofSegment: 1), "前提: 段の終わり（付き）")
    let client = opened.surface.placed.view
    let caret = client.convert(
      window.convertFromScreen(
        client.firstRect(
          forCharacterRange: NSRange(location: wrap.column(ofSegment: 1), length: 0),
          actualRange: nil)),
      from: nil)
    let first = point(opened, row: 0, column: 0)
    XCTAssertEqual(caret.midY, first.y, accuracy: 0.5, "1 段目")
    XCTAssertGreaterThan(caret.minX, first.x, "段の頭ではなく終わり")
    let union = client.convert(
      window.convertFromScreen(client.unionRectInVisibleSelectedRange), from: nil)
    XCTAssertEqual(union.midY, first.y, accuracy: 0.5, "選択の矩形も 1 段目")
  }

  func testRevealingARangeInALaterSegmentShowsThatSegment() throws {
    let opened = try opened((0..<600).map { "w\($0)" }.joined(separator: " ") + "\n")
    let rows = opened.surface.rows
    let target =
      (opened.document.text.substring(
        NSRange(location: 0, length: opened.document.text.lineEnd(0))) as NSString).range(
        of: "w555")
    let segment = rows.segment(ofColumn: target.location, line: 0)
    let viewport = opened.surface.viewport
    XCTAssertGreaterThan(
      CGFloat(segment), CGFloat(viewport.top.offset) + viewport.visibleLines, "前提: 画面の下の外")
    opened.surface.reveal(target, policy: .centerIfOutside)
    let shown = opened.surface.viewport
    XCTAssertEqual(shown.top.line, 0)
    XCTAssertLessThanOrEqual(shown.top.offset, segment)
    XCTAssertLessThan(
      CGFloat(segment), CGFloat(shown.top.offset) + shown.visibleLines, "一致の段が見える")
  }

  func testTheMouseLandsOnTheSegmentEndFromItsRight() throws {
    let opened = try opened(words)
    let wrap = try wrap(opened)
    let editor = opened.surface.editor
    let end = wrap.column(ofSegment: 1)
    let last = point(opened, row: 0, column: CGFloat(end - 1) + 0.5)
    opened.surface.selectedRange = NSRange(location: 0, length: end)
    try mouse(opened, .leftMouseDown, at: last)
    try mouse(opened, .leftMouseUp, at: last)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: end, length: 0), "選択の中を押して離す")
    XCTAssertTrue(editor.state.cursors.primary.upstream, "段の終わり")
    let right = CGPoint(
      x: opened.surface.surfaceLayout.text.maxX - 2, y: point(opened, row: 0, column: 0).y)
    try mouse(opened, .leftMouseDown, at: point(opened, row: 0, column: 1), clicks: 2)
    try mouse(opened, .leftMouseDragged, at: right, clicks: 2)
    try mouse(opened, .leftMouseUp, at: right, clicks: 2)
    XCTAssertEqual(NSMaxRange(opened.surface.selectedRange), end, "語の単位のドラッグ")
    XCTAssertTrue(editor.state.cursors.primary.upstream, "段の終わり")
  }

  func testPressingRightOfTheBottomSegmentDoesNotScroll() throws {
    let opened = try opened((0..<600).map { "w\($0)" }.joined(separator: " ") + "\n")
    let surface = opened.surface
    let bottom = Int(surface.viewport.visibleLines) - 1
    XCTAssertLessThan(bottom + 1, try wrap(opened).segments, "前提: 下に続きの段がある")
    let before = surface.scrollPosition
    let at = CGPoint(
      x: surface.surfaceLayout.text.maxX - 2, y: point(opened, row: bottom, column: 0).y)
    try mouse(opened, .leftMouseDown, at: at)
    try mouse(opened, .leftMouseUp, at: at)
    XCTAssertEqual(surface.caretLocation, try wrap(opened).column(ofSegment: bottom + 1))
    XCTAssertTrue(surface.editor.state.cursors.primary.upstream)
    XCTAssertEqual(surface.scrollPosition, before, "スクロールしない")
  }

  func testDraggingAboveTheTextExtendsToTheTopVisibleSegment() throws {
    let opened = try opened((0..<600).map { "w\($0)" }.joined(separator: " ") + "\n")
    let surface = opened.surface
    let wrap = try wrap(opened)
    let pointer = try XCTUnwrap((surface.placed.view as? MetalTextView)?.pointer)
    surface.scroll(toFirstLine: 20)
    try mouse(opened, .leftMouseDown, at: point(opened, row: 3, column: 2))
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: 100, y: 1))
    pointer.frame(now: 10)
    pointer.frame(now: 10.1)
    let top = surface.viewport.top
    XCTAssertEqual(top.line, 0)
    XCTAssertGreaterThan(top.offset, 0, "前提: 続きの段が上端")
    XCTAssertEqual(surface.selectedRange.location, wrap.column(ofSegment: top.offset), "上端の段の頭")
    try mouse(opened, .leftMouseUp, at: CGPoint(x: 100, y: 1))
  }

  func testDraggingBelowTheTextStopsAtTheBottomVisibleSegmentOfTheLastLine() throws {
    let last = (0..<600).map { "w\($0)" }.joined(separator: " ")
    let opened = try opened(String(repeating: "line\n", count: 30) + last)
    let surface = opened.surface
    let pointer = try XCTUnwrap((surface.placed.view as? MetalTextView)?.pointer)
    surface.scroll(toFirstLine: 30)
    try mouse(opened, .leftMouseDown, at: point(opened, row: 2, column: 2))
    let below = CGPoint(x: 100, y: surface.placed.view.bounds.height + 1)
    try mouse(opened, .leftMouseDragged, at: below)
    pointer.frame(now: 10)
    pointer.frame(now: 10.1)
    let viewport = surface.viewport
    let segments = surface.rows.segments(ofLine: 30)
    XCTAssertEqual(viewport.top.line, 30, "前提: 最終行が上端")
    XCTAssertLessThan(
      CGFloat(viewport.top.offset) + viewport.visibleLines, CGFloat(segments - 1),
      "前提: 最終行の最後の段は見えていない")
    let end = NSMaxRange(surface.selectedRange)
    XCTAssertLessThan(end, opened.document.text.length, "文書の末尾まで伸ばさない")
    XCTAssertLessThan(
      CGFloat(surface.rows.segment(ofColumn: end - opened.document.text.lineStart(30), line: 30)),
      CGFloat(viewport.top.offset) + viewport.visibleLines, "見えている段まで")
    try mouse(opened, .leftMouseUp, at: below)
  }

  func testALinkOnAnIndentedContinuationSegmentIsFoundUnderThePointer() throws {
    let indent = "        "
    let url = "https://example.com/wrapped"
    let opened = try opened(
      indent + (0..<30).map { "w\($0)" }.joined(separator: " ") + " " + url + " tail\n")
    let wrap = try wrap(opened)
    let location = (text(opened.document) as NSString).range(of: url).location
    let segment = opened.surface.rows.segment(ofColumn: location, line: 0)
    XCTAssertGreaterThan(segment, 0, "前提: URL は続きの段")
    XCTAssertEqual(
      opened.surface.rows.segment(ofColumn: location + url.utf16.count - 1, line: 0), segment,
      "前提: URL は 1 つの段に収まる")
    let column = CGFloat(
      indent.count + location + url.utf16.count - 1 - wrap.column(ofSegment: segment))
    XCTAssertEqual(
      opened.surface.link(at: point(opened, row: segment, column: column))?.raw, url)
  }
}
