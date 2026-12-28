import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceDecorTests: EngineTestCase {
  private let style = EngineTestCase.style()

  private func rowMidY(_ row: Int) -> CGFloat {
    style.topInset + CGFloat(row) * style.lineHeight + style.lineHeight / 2
  }

  private func x(_ opened: Opened, _ column: CGFloat) -> CGFloat {
    opened.surface.config.columnWidth(lineCount: opened.document.text.lineCount)
      + column * opened.surface.config.cell
  }

  func testTabWidthFollowsTheIndentUnit() throws {
    let opened = try open("f {\n  a\n\t\tx\n}\n", name: "a.txt")
    let shot = try pixelShot(opened)
    XCTAssertEqual(opened.document.indentation.unit, 2)
    XCTAssertTrue(shot.hasInk(x(opened, 4.5), rowMidY(2)), "2 個のタブの後の字は 4 桁目")
    XCTAssertFalse(shot.hasInk(x(opened, 8.5), rowMidY(2)), "既定の 4 桁のタブなら立つ 8 桁目には無い")

    opened.surface.setIndentation(Indentation(unit: 4, usesTabs: false))
    let widened = try pixelShot(opened)
    XCTAssertTrue(widened.hasInk(x(opened, 8.5), rowMidY(2)), "単位が 4 桁に替われば 8 桁目")
    XCTAssertFalse(widened.hasInk(x(opened, 4.5), rowMidY(2)), "前の幅の 4 桁目には残らない")
  }

  func testWhitespaceDotsOnlyAtBoundaries() throws {
    let opened = try open("  a b  c \n\td\n", name: "a.txt")
    let shot = try pixelShot(opened)
    let dot = { (column: CGFloat) in shot.hasInk(self.x(opened, column + 0.5), self.rowMidY(0)) }
    XCTAssertTrue(dot(0) && dot(1), "行頭")
    XCTAssertFalse(dot(3), "単語間の 1 個")
    XCTAssertTrue(dot(5) && dot(6), "2 個の連続")
    XCTAssertTrue(dot(8), "行末")
    XCTAssertFalse(shot.hasInk(x(opened, 2), rowMidY(1)), "タブには無い")
  }

  private func hover(_ opened: Opened, at point: CGPoint, command: Bool = true) {
    let view = opened.surface.placed.view
    opened.surface.placed.view.pointer.updatePointer(
      at: view.convert(point, to: nil), flags: command ? .command : [], of: opened.surface,
      in: view)
  }

  private func focusedHost(_ text: String, name: String) throws -> Opened {
    let opened = try open(text, name: name)
    _ = host(opened)
    opened.surface.updateFocus(true)
    return opened
  }

  private func underlineY(_ opened: Opened, row: Int = 0) -> CGFloat {
    let config = opened.surface.config
    return config.topInset + CGFloat(row) * config.lineHeight + config.baseline + 3 + 0.25
  }

  func testLinkUnderlineShowsOnlyUnderTheCommandHoveredURL() throws {
    let opened = try focusedHost(
      "see https://example.com/a. ok\nsee file:///a.txt. ok\n", name: "a.txt")
    let y0 = underlineY(opened, row: 0)
    let y1 = underlineY(opened, row: 1)
    XCTAssertFalse(try pixelShot(opened).hasInk(x(opened, 10.5), y0), "普段は下線が無い")
    XCTAssertFalse(try pixelShot(opened).hasInk(x(opened, 10.5), y1), "file:// も普段は下線が無い")

    hover(opened, at: point(opened, row: 0, column: 10))
    let shot = try pixelShot(opened)
    XCTAssertEqual(shot.rgb(x(opened, 10.5), y0), [204, 204, 204], "URL の中は文字の色")
    XCTAssertEqual(shot.rgb(x(opened, 4.5), y0), [204, 204, 204], "URL の左端から")
    XCTAssertFalse(shot.hasInk(x(opened, 3.5), y0), "URL の前には無い")
    XCTAssertFalse(shot.hasInk(x(opened, 25.5), y0), "末尾の句読点には無い")

    hover(opened, at: point(opened, row: 1, column: 10))
    let fileShot = try pixelShot(opened)
    XCTAssertEqual(fileShot.rgb(x(opened, 10.5), y1), [204, 204, 204], "file:// の下線も文字の色")
    XCTAssertEqual(fileShot.rgb(x(opened, 4.5), y1), [204, 204, 204], "file:// の左端から")
    XCTAssertFalse(fileShot.hasInk(x(opened, 3.5), y1), "file:// の前には無い")
    XCTAssertFalse(fileShot.hasInk(x(opened, 17.5), y1), "file:// の末尾句読点には無い")

    hover(opened, at: point(opened, row: 0, column: 10), command: false)
    XCTAssertFalse(try pixelShot(opened).hasInk(x(opened, 10.5), y0), "⌘ を離せば消える")
    hover(opened, at: point(opened, row: 0, column: 1))
    XCTAssertFalse(try pixelShot(opened).hasInk(x(opened, 10.5), y0), "ポインタが URL の外なら引かない")
  }

  func testLinkUnderlineNeedsFocus() throws {
    let opened = try focusedHost("see https://example.com/a ok\n", name: "a.txt")
    opened.surface.updateFocus(false)
    hover(opened, at: point(opened, row: 0, column: 10))
    XCTAssertFalse(try pixelShot(opened).hasInk(x(opened, 10.5), underlineY(opened)))
  }

  func testLinkUnderlineShowsWhileTypingGoesToAZoneField() throws {
    let opened = try focusedHost("see https://example.com/a ok\n\n\n", name: "a.txt")
    let field = ZoneTextField(id: "reply", style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: "返信の入力欄つきのスレッド。", field: field)
    thread.surface = opened.surface
    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows:
        SurfaceRows(insertions: [RowInsertion(line: 2, content: .zone(thread))]))
    opened.surface.focus(field)
    XCTAssertEqual(opened.surface.primary, .field("reply"), "前提: 打鍵の行き先は入力欄")

    hover(opened, at: point(opened, row: 0, column: 10))
    XCTAssertTrue(try pixelShot(opened).hasInk(x(opened, 10.5), underlineY(opened)))
  }

  func testLinkUnderlineFollowsThePointerThroughScrolling() throws {
    let opened = try focusedHost(
      "see https://example.com/a ok\n" + String(repeating: "plain\n", count: 80), name: "a.txt")
    hover(opened, at: point(opened, row: 0, column: 10))
    XCTAssertTrue(try pixelShot(opened).hasInk(x(opened, 10.5), underlineY(opened)), "前提: 下線がある")
    opened.surface.scroll(toFirstLine: 1)
    XCTAssertFalse(
      try pixelShot(opened).hasInk(x(opened, 10.5), underlineY(opened)), "ポインタの下は URL の無い行")
  }

  func testLinkUnderlineInACommentTakesTheCommentColor() throws {
    let opened = try focusedHost("// see https://a.b/c now\n", name: "a.swift")
    hover(opened, at: point(opened, row: 0, column: 12))
    let shot = try pixelShot(opened)
    let y = underlineY(opened)
    let comment = [107, 153, 84]
    for column: CGFloat in [7.5, 12.5, 18.5] {
      let ink = shot.rgb(x(opened, column), y)
      XCTAssertTrue(zip(ink, comment).allSatisfy { abs($0 - $1) <= 1 }, "\(column) 桁: \(ink)")
    }
  }

  func testDecorationsAreDrawnOverTheSelection() throws {
    let opened = try open("    a\n    b\n", name: "a.txt")
    opened.surface.selectedRange = NSRange(location: 0, length: 5)
    let shot = try pixelShot(opened)
    XCTAssertEqual(
      shot.rgb(x(opened, 1.5), rowMidY(0)), shot.rgb(x(opened, 1.5), rowMidY(1)),
      "選択の中の点は選択の外の点と同じ色")
    XCTAssertEqual(shot.rgb(x(opened, 1.05), rowMidY(0)), [59, 61, 66], "点の間は選択の地（焦点が無いので弱い色）")
  }

  func testLinkUnderlineCoversEverySegmentOfAWrappedURL() throws {
    let lead = String(repeating: "x ", count: 40)
    let url = "https://example.com/" + (0..<20).map { "p\($0)" }.joined(separator: "/")
    let opened = try focusedHost(lead + url + " end\n", name: "a.txt")
    let wrap = try XCTUnwrap(opened.surface.rows.wrap(ofLine: 0), "前提: 行 0 は折り返す")
    let start = (lead as NSString).length
    let segment = opened.surface.rows.segment(ofColumn: start, line: 0)
    let next = wrap.column(ofSegment: segment + 1)
    XCTAssertLessThan(next, start + (url as NSString).length, "前提: URL は段をまたぐ")
    let head = CGFloat(start - wrap.column(ofSegment: segment)) + 1.5
    hover(opened, at: point(opened, row: segment + 1, column: 1))
    let shot = try pixelShot(opened)
    XCTAssertTrue(shot.hasInk(x(opened, head), underlineY(opened, row: segment)), "前の段の部分")
    XCTAssertTrue(shot.hasInk(x(opened, 1.5), underlineY(opened, row: segment + 1)), "次の段の部分")
  }

  func testLinkSchemesRestrictsUnderlineAndHitTestWithoutCacheBleed() throws {
    let opened = try focusedHost(
      "see https://example.com/a ok\nsee file:///tmp/a.txt ok\n", name: "a.txt")
    let webPoint = point(opened, row: 0, column: 10)
    let filePoint = point(opened, row: 1, column: 10)
    let y0 = underlineY(opened, row: 0)
    let y1 = underlineY(opened, row: 1)

    hover(opened, at: filePoint)
    XCTAssertEqual(opened.surface.link(at: filePoint)?.raw, "file:///tmp/a.txt")
    XCTAssertTrue(try pixelShot(opened).hasInk(x(opened, 10.5), y1), "前提: .all では file:// に下線")

    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, linkSchemes: .web), rows: SurfaceRows())
    hover(opened, at: filePoint)
    XCTAssertNil(opened.surface.link(at: filePoint), ".web では file:// が非リンク")
    XCTAssertFalse(
      try pixelShot(opened).hasInk(x(opened, 10.5), y1), ".web 切替後はキャッシュ混線せず file:// 下線が消える")

    hover(opened, at: webPoint)
    XCTAssertEqual(opened.surface.link(at: webPoint)?.raw, "https://example.com/a")
    XCTAssertTrue(try pixelShot(opened).hasInk(x(opened, 10.5), y0), ".web でも https:// は下線が出る")

    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, linkSchemes: .all), rows: SurfaceRows())
    hover(opened, at: filePoint)
    XCTAssertEqual(opened.surface.link(at: filePoint)?.raw, "file:///tmp/a.txt")
    XCTAssertTrue(
      try pixelShot(opened).hasInk(x(opened, 10.5), y1), ".all 復帰後もキャッシュ混線せず file:// 下線が戻る")
  }

  func testMailtoOnlyLineShowsUnderlineAndHitTestWhenMailtoSchemeIsEnabled() throws {
    let opened = try focusedHost("see mailto:a@example.org ok\n", name: "a.txt")
    let mailPoint = point(opened, row: 0, column: 10)
    let y0 = underlineY(opened, row: 0)

    hover(opened, at: mailPoint)
    XCTAssertNil(opened.surface.link(at: mailPoint), "既定の .all では mailto: が非リンク")
    XCTAssertFalse(
      try pixelShot(opened).hasInk(x(opened, 10.5), y0), "既定の .all では mailto: に下線が無い")

    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, linkSchemes: [.web, .mailto]), rows: SurfaceRows())
    hover(opened, at: mailPoint)
    XCTAssertEqual(opened.surface.link(at: mailPoint)?.raw, "mailto:a@example.org")
    let shot = try pixelShot(opened)
    XCTAssertTrue(shot.hasInk(x(opened, 10.5), y0), "mailto: のみの行でも下線が描画される")
    XCTAssertTrue(shot.hasInk(x(opened, 4.5), y0), "mailto: の左端から下線が出る")
    XCTAssertFalse(shot.hasInk(x(opened, 3.5), y0), "mailto: の前には下線が無い")
    XCTAssertFalse(shot.hasInk(x(opened, 24.5), y0), "mailto: の後には下線が無い")

    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, linkSchemes: .mailto), rows: SurfaceRows())
    hover(opened, at: mailPoint)
    XCTAssertEqual(opened.surface.link(at: mailPoint)?.raw, "mailto:a@example.org")
    XCTAssertTrue(
      try pixelShot(opened).hasInk(x(opened, 10.5), y0), ".mailto 単独指定でも下線が描画される")
  }
}
