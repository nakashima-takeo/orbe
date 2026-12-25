import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceRowsTests: EngineTestCase {
  let size = CGSize(width: 600, height: 400)

  func openRows(_ count: Int = 80) throws -> Opened {
    let opened = try open(rows(count), size: size)
    opened.surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    return opened
  }

  let inserted = InsertedText()

  func insert(_ lines: [String], at line: Int) -> RowInsertion {
    RowInsertion(line: line, content: .lines(inserted.lines(lines)))
  }

  func placed(_ insertions: [RowInsertion]) -> SurfaceRows {
    SurfaceRows(insertions: insertions, sources: [inserted])
  }

  func testInsertedLinesPushTheLinesBelowDown() throws {
    let opened = try openRows()
    let text = opened.document.text
    var baseline = self.text(opened.document).components(separatedBy: "\n")
    for row in [1, 4, 6] { baseline[row] = "old \(row)" }
    baseline.insert("gone", at: 8)
    opened.document.baseline = baseline.joined(separator: "\n")
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    XCTAssertFalse(opened.surface.drawn.marks.bars.isEmpty, "前提: 上と下の印・削除の印が届いている")
    opened.surface.selectedRange = NSRange(
      location: text.lineStart(1) + 2, length: text.lineStart(6) + 4 - text.lineStart(1) - 2)
    opened.surface.setHighlights([NSRange(location: text.lineStart(5), length: 3)], for: .findMatch)
    let before = try pixelShot(opened)
    opened.surface.setRows(
      placed([insert(["- removed one", "- removed two"], at: 3)]))
    let after = try pixelShot(opened)
    let config = opened.surface.config
    let right = Int(opened.surface.surfaceLayout.text.maxX * 2)
    let column = config.columnWidth(lineCount: opened.document.text.lineCount)
    let split = Int((config.topInset + 3 * config.lineHeight) * 2)
    let shift = Int(2 * config.lineHeight * 2)
    XCTAssertEqual(rowsDiffer(before, after, x: 0..<right, y: 0..<split, dy: 0), 0, "上の行は動かない")
    XCTAssertEqual(
      rowsDiffer(before, after, x: 0..<right, y: split..<(after.height - shift), dy: shift), 0,
      "下の行は本文も行番号も差し込みの高さだけ下がる")
    XCTAssertTrue(
      stride(from: column, to: column + 60, by: 0.5).contains {
        after.hasInk($0, config.topInset + 3.5 * config.lineHeight)
      }, "差し込んだ行の字が描かれる")
    XCTAssertFalse(
      stride(from: 0, to: column - config.marks.gutterWidth, by: 0.5).contains {
        after.hasInk($0, config.topInset + 3.5 * config.lineHeight)
          || after.hasInk($0, config.topInset + 4.5 * config.lineHeight)
      }, "差し込んだ行には行番号が無い")
  }

  func testInsertedLinesHitTheStartOfTheNextLine() throws {
    let opened = try openRows(10)
    opened.surface.setRows(
      placed([insert(["- gone"], at: 3), insert(["- tail"], at: 10)]))
    let config = opened.surface.config
    let inserted = CGPoint(
      x: config.columnWidth(lineCount: 10) + 2 * config.cell,
      y: config.topInset + 3.5 * config.lineHeight)
    let text = opened.document.text
    XCTAssertEqual(opened.surface.hit(inserted)?.offset, text.lineStart(3))
    XCTAssertNil(opened.surface.character(at: inserted), "差し込んだ行の字には当たらない")
    let below = CGPoint(x: inserted.x, y: config.topInset + 4.5 * config.lineHeight)
    XCTAssertEqual(opened.surface.hit(below)?.row, 3, "差し込みの下は 1 行ずれた文書の行")
    let tail = CGPoint(x: inserted.x, y: config.topInset + 11.5 * config.lineHeight)
    XCTAssertEqual(opened.surface.hit(tail)?.offset, text.length, "最終行の後の差し込みは本文の終わり")
  }

  func testRowsAboveTheViewportKeepTheFirstVisibleLineInPlace() throws {
    let opened = try openRows()
    let surface = opened.surface
    surface.scroll(toFirstLine: 30.25)
    surface.flush()
    let offset = surface.scrollPosition.y - surface.rows.y(ofLine: 30)
    let viewport = surface.viewport
    let above = insert(["a", "b", "c"], at: 10)
    let below = insert(["d"], at: 70)
    surface.setRows(placed([above]))
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.y - surface.rows.y(ofLine: 30), offset, accuracy: 1e-9)
    XCTAssertEqual(surface.viewport, viewport, "見えている範囲は同じ")
    let top = surface.scrollPosition.y
    surface.setRows(placed([above, below]))
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.y, top, "下の差し込みでは動かない")
    surface.setRows(SurfaceRows())
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.y - surface.rows.y(ofLine: 30), offset, accuracy: 1e-9)
  }

  func testPlacingTheSamePresentationAndRowsAgainDoesNotWrite() throws {
    let opened = try openRows()
    let surface = opened.surface
    let presentation = SurfacePresentation(showsMinimap: false)
    let rows = placed([insert(["a"], at: 3)])
    surface.setPresentation(presentation, rows: rows)
    let revision = surface.drawn.revision
    surface.setPresentation(presentation, rows: rows)
    XCTAssertEqual(surface.drawn.revision, revision, "同じ構成と並び")
    var numbered = presentation
    numbered.numberColumns = 2
    surface.setPresentation(numbered, rows: rows)
    let restyled = surface.drawn.revision
    XCTAssertGreaterThan(restyled, revision, "構成だけが違う")
    XCTAssertEqual(surface.presentation, numbered)
    surface.setPresentation(numbered, rows: SurfaceRows())
    XCTAssertGreaterThan(surface.drawn.revision, restyled, "並びだけが違う")
    XCTAssertTrue(surface.rows.boundaries.isEmpty)
  }

  func testRowsChangedWhileBouncingKeepTheBounce() throws {
    let opened = try openRows()
    let surface = opened.surface
    let lineCount = opened.document.text.lineCount
    opened.stack.scrollToDocumentEdge(end: true)
    surface.scroll(toFirstLine: 1e9)
    surface.flush()
    surface.placed.scroll(ScrollInput(timestamp: 1, delta: .zero, precise: true, phase: .began))
    surface.placed.scroll(
      ScrollInput(timestamp: 1.01, delta: SIMD2(0, -200), precise: true, phase: .changed))
    let beyond = surface.scrollPosition.y - surface.rows.y(ofLine: lineCount - 1)
    XCTAssertGreaterThan(beyond, 0, "前提: 最後の行より先へ引っ張っている")
    surface.setRows(placed([insert(["a", "b"], at: 10)]))
    surface.flush()
    XCTAssertEqual(
      surface.scrollPosition.y - surface.rows.y(ofLine: lineCount - 1), beyond, accuracy: 1e-9,
      "端に収めない")
    surface.placed.scroll(ScrollInput(timestamp: 1.02, delta: .zero, precise: true, phase: .ended))
    XCTAssertEqual(
      surface.placed.scroll.peek(at: 3).position.y, surface.rows.lastTop(lineCount: lineCount),
      accuracy: 0.5, "離せば新しい端へ戻る")
  }

  func testScrollingUsesTheHeightOfTheRows() throws {
    let opened = try openRows()
    let surface = opened.surface
    let lineCount = opened.document.text.lineCount
    surface.setRows(
      placed([
        insert(["a", "b", "c"], at: 20), insert(["x", "y"], at: lineCount),
      ])
    )
    let limits = surface.scrollState().limits
    XCTAssertEqual(limits.maximum.y, surface.rows.lastTop(lineCount: lineCount))
    XCTAssertEqual(
      limits.maximum.y, Double(lineCount + 3 + 1) * Double(surface.config.lineHeight),
      "最終行の後の 2 行の最後が最上段")
    opened.stack.scrollToDocumentEdge(end: true)
    XCTAssertEqual(
      surface.scrollPosition.y, surface.rows.totalHeight(lineCount: lineCount) - limits.viewport.y)
    let text = opened.document.text
    surface.reveal(NSRange(location: text.lineStart(40), length: 0), policy: .center)
    let lineHeight = Double(surface.config.lineHeight)
    XCTAssertEqual(
      surface.rows.y(ofLine: 40) - surface.scrollPosition.y,
      (limits.viewport.y / lineHeight / 2 - 0.5) * lineHeight, accuracy: 1e-9,
      "行 40 が中央（上の 3 行を数えた位置）")
  }

  func testPagingCountsTheInsertedRows() throws {
    let opened = try openRows()
    let surface = opened.surface
    surface.setRows(placed([insert(["a", "b", "c", "d"], at: 5)]))
    surface.selectedRange = NSRange(location: 0, length: 0)
    let pageLines = try XCTUnwrap(surface.bodySite.editingEnvironment()).pageLines
    surface.editor.perform(.move(.pageDown, extending: false))
    XCTAssertEqual(
      opened.document.text.row(containing: surface.caretLocation), pageLines - 4,
      "4 行の差し込みの分だけ手前の行")
  }

  func testWithoutTheMinimapTheRightColumnIsTheScrollbar() throws {
    let opened = try openRows()
    XCTAssertEqual(
      opened.surface.surfaceLayout.rightColumnWidth, EngineTestCase.overviewStyle().scrollbar.width)
    _ = opened.surface.snapshot()
    XCTAssertNil(opened.surface.placementBox.read(), "ミニマップを組まない")
    opened.surface.setPresentation(.code, rows: SurfaceRows())
    XCTAssertGreaterThan(
      opened.surface.surfaceLayout.rightColumnWidth, EngineTestCase.overviewStyle().scrollbar.width)
  }

  private func rowsDiffer(
    _ before: PixelShot, _ after: PixelShot, x: Range<Int>, y: Range<Int>, dy: Int
  ) -> Int {
    var count = 0
    for row in y {
      for column in x {
        let a = (row * before.width + column) * 4
        let b = ((row + dy) * after.width + column) * 4
        if before.bytes[a..<a + 3] != after.bytes[b..<b + 3] { count += 1 }
      }
    }
    return count
  }
}
