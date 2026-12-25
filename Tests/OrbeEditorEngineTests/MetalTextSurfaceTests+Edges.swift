import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension MetalTextSurfaceTests {
  func testAnEmptyDocumentHasAViewportAndLineOne() throws {
    let empty = try open("", name: "a.txt")
    XCTAssertEqual(empty.surface.viewport.top, RowPosition(line: 0))
    XCTAssertGreaterThan(empty.surface.viewport.visibleLines, 0)
    let config = empty.surface.config
    let shot = try pixelShot(empty)
    let y = config.topInset + config.lineHeight / 2
    XCTAssertTrue(
      stride(from: CGFloat(1), to: config.gutterWidth, by: 0.5).contains { shot.hasInk($0, y) },
      "行番号の 1 が描かれる")

    let opened = try open((0..<100).map { "row \($0)" }.joined(separator: "\n"), name: "b.txt")
    opened.surface.scroll(toFirstLine: 50)
    opened.surface.replaceAll(with: "")
    XCTAssertEqual(opened.surface.viewport.top, RowPosition(line: 0), "消せば先頭")
    XCTAssertEqual(opened.surface.scrollPosition.y, 0)
  }

  func testEndKeyShowsTheLastScreen() throws {
    let opened = try open((0..<100).map { "row \($0)" }.joined(separator: "\n") + "\n")
    _ = host(opened)
    opened.surface.placed.view.scrollToEndOfDocument(nil)
    let (first, visible) = opened.surface.viewportLines
    XCTAssertEqual(first + visible, CGFloat(opened.document.text.lineCount), accuracy: 0.01)
    XCTAssertEqual(opened.surface.caretLocation, 0)
  }

  func testRowsWhoseRolesAloneChangeAreRedrawn() throws {
    var lines = (0..<30).map { "let value\($0) = \($0)" }
    lines[20] = "// */"
    let opened = try open(
      lines.joined(separator: "\n") + "\n", size: CGSize(width: 400, height: 300))
    _ = try pixelShot(opened)
    opened.surface.selectedRange = NSRange(location: opened.document.text.lineStart(2), length: 0)
    opened.surface.editor.perform(.insert("/*"))
    _ = try pixelShot(opened)
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    let untouched = NSRange(location: opened.document.text.lineStart(5), length: 3)
    XCTAssertEqual(
      opened.document.roles.roles(in: untouched).map(\.role), [.comment],
      "前提: 本文の変わらない行がコメントの役割になった")
    opened.surface.selectedRange = NSRange(location: 0, length: 0)
    var edited = lines
    edited[2] = "/*" + edited[2]
    let fresh = try open(
      edited.joined(separator: "\n") + "\n", size: CGSize(width: 400, height: 300))
    XCTAssertTrue(try pixelShot(opened).bytes == (try pixelShot(fresh)).bytes, "開き直したのと同じ絵")
  }

  func testTheNumberColumnWidensWithTheKeystrokeThatAddsADigit() throws {
    let config = SurfaceConfig(style: Self.style(), omittedLabel: { "\($0)" })
    let digits = try XCTUnwrap(
      (1...7).first {
        config.columnWidth(lineCount: Int(pow(10, Double($0))))
          > config
          .columnWidth(lineCount: Int(pow(10, Double($0))) - 1)
      }, "前提: いずれかの桁で列が広がる")
    let count = Int(pow(10, Double(digits)))
    let opened = try open(
      String(repeating: "x\n", count: count - 2) + "x", name: "a.txt", waitForColors: false)
    XCTAssertEqual(opened.document.text.lineCount, count - 1)
    let narrow = opened.surface.surfaceLayout
    opened.surface.selectedRange = NSRange(location: opened.document.text.length, length: 0)
    opened.surface.editor.perform(.newline(indents: false))
    let wide = opened.surface.surfaceLayout
    XCTAssertGreaterThan(wide.column, narrow.column)
    XCTAssertEqual(wide.text.minX, wide.column, "本文の区画は列の右から")
    XCTAssertEqual(opened.surface.drawn.content?.text.lineCount, count, "同じ取引で出す")
  }
}
