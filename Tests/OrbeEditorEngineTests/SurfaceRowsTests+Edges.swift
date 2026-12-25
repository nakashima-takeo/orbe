import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceRowsTests {
  func testPagingUpJumpsOverABlockTallerThanThePage() throws {
    let opened = try openRows()
    let surface = opened.surface
    surface.setRows(placed([insert((0..<50).map { "inserted \($0)" }, at: 10)]))
    let text = opened.document.text
    surface.selectedRange = NSRange(location: text.lineStart(10), length: 0)
    let pageLines = try XCTUnwrap(surface.bodySite.editingEnvironment()).pageLines
    XCTAssertLessThan(pageLines, 50, "前提: 差し込みはページより高い")
    surface.editor.perform(.move(.pageUp, extending: false))
    XCTAssertEqual(text.row(containing: surface.caretLocation), 9, "差し込みの上の文書の行")
  }

  func testABlockAtTheTopOfTheDocumentStaysInViewAtPositionZero() throws {
    let opened = try openRows()
    let surface = opened.surface
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.y, 0, "前提: 先頭")
    let lines = inserted.lines(["a", "b", "c", "d", "e"])
    surface.setRows(placed([RowInsertion(line: 0, content: .lines(Array(lines[..<3])))]))
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.y, 0)
    surface.setRows(placed([RowInsertion(line: 0, content: .lines(lines))]))
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.y, 0, "伸ばしても")
  }

  func testRowsPlacedRightAfterARevealKeepTheRevealedLine() throws {
    let opened = try openRows()
    let surface = opened.surface
    surface.flush()
    let text = opened.document.text
    surface.reveal(NSRange(location: text.lineStart(40), length: 0), policy: .center)
    let centered = surface.rows.y(ofLine: 40) - surface.scrollPosition.y
    surface.setRows(placed([insert(["a", "b", "c"], at: 10)]))
    surface.flush()
    XCTAssertEqual(
      surface.rows.y(ofLine: 40) - surface.scrollPosition.y, centered, accuracy: 1e-9,
      "行 40 は見せた位置のまま")
  }

  func testTheGitBarBreaksAtTheBlockItSpans() throws {
    let opened = try openRows(20)
    var baseline = text(opened.document).components(separatedBy: "\n")
    for row in [2, 3] { baseline[row] = "old \(row)" }
    opened.document.baseline = baseline.joined(separator: "\n")
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    opened.surface.setRows(placed([insert(["- one", "- two"], at: 3)]))
    let shot = try pixelShot(opened)
    let config = opened.surface.config
    let column = config.columnWidth(lineCount: opened.document.text.lineCount)
    let marks = stride(from: column - config.marks.gutterWidth, to: column, by: 0.5)
    let inked = { (y: CGFloat) in marks.contains { shot.hasInk($0, config.topInset + y) } }
    XCTAssertTrue(inked(2.5 * config.lineHeight), "行 2 の印")
    XCTAssertFalse(inked(3.5 * config.lineHeight), "差し込んだ行には印が無い")
    XCTAssertFalse(inked(4.5 * config.lineHeight))
    XCTAssertTrue(inked(5.5 * config.lineHeight), "差し込みの下へ下がった行 3 の印")
  }

  func testInputMethodGeometryBelowABlockCountsTheBlock() throws {
    let opened = try openRows(20)
    let window = host(opened, size: size)
    fakeInputMethod(opened)
    let surface = opened.surface
    let view = surface.placed.view
    surface.setRows(placed([insert(["a", "b", "c"], at: 3)]))
    let text = opened.document.text
    surface.selectedRange = NSRange(location: text.lineStart(5), length: 0)
    replay([.mark("か")], on: opened)
    let config = surface.config
    let rect = view.convert(
      window.convertFromScreen(
        view.firstRect(forCharacterRange: view.markedRange(), actualRange: nil)), from: nil)
    XCTAssertEqual(rect.minY, config.topInset + CGFloat(surface.rows.y(ofLine: 5)), accuracy: 0.5)
    let below = CGPoint(
      x: config.columnWidth(lineCount: text.lineCount) + 2.3 * config.cell,
      y: config.topInset + CGFloat(surface.rows.y(ofLine: 7)) + config.lineHeight / 2)
    XCTAssertEqual(
      view.characterIndex(for: window.convertPoint(toScreen: view.convert(below, to: nil))),
      opened.document.text.lineStart(7) + 2, "未確定を含む今の本文の位置")
  }
}
