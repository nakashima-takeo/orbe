import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 行の中へ字を差し込んだ面——差し込んだ字も幅に数えて折り返し、差し込みだけを置き直しても、見えている先頭の段は動かない。
/// 壊れると、書き換えた行の消えた字が右端で切れる・裏の結果が届くたびに読んでいた位置が動く。
@MainActor
final class SurfaceInsertedCharactersTests: EngineTestCase {
  let size = CGSize(width: 320, height: 200)

  /// 差し込みを置ける構成（型 0 と、字の見え方 0）。
  var inline: SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, showsMarks: false, lineStyles: [LineStyle(background: .color(.gray))],
      characterStyles: [CharacterStyle(background: .red)])
  }

  /// 語が並ぶ長い行。
  func long(_ tag: String, words: Int = 30) -> String {
    (0..<words).map { "\(tag)\($0)" }.joined(separator: " ")
  }

  /// 本文 `body` を開き、出どころの行 `source` を指せる並びを置いた面。
  func opened(
    _ body: String, source: [String], _ inserted: InsertedCharacters = InsertedCharacters()
  ) throws -> Opened {
    let opened = try open(body, name: "a.txt", size: size)
    _ = host(opened, size: size)
    let text = InsertedText()
    _ = text.lines(source)
    opened.surface.setPresentation(
      inline, rows: SurfaceRows(sources: [text], insertedCharacters: inserted))
    _ = opened.surface.snapshot()
    return opened
  }

  /// 文書の行 `line` の列 `columns` に付けて、出どころの行 `source` の字 `text` を差し込む。
  func inserting(
    _ text: Range<Int>, ofLine source: Int, at columns: Range<Int>, line: Int
  ) -> InsertedCharacters {
    var inserted = InsertedCharacters()
    inserted.document.append(
      InsertedCharacters.Row(line: line, source: 0, sourceLine: source),
      [InsertedCharacters.Span(columns: columns, text: text, style: 0)])
    return inserted
  }

  /// 差し込みで始まる段が先頭に見えている間に、ほかの行の差し込みが変わっても、その段が動かない。その差し込みが無くなれば、
  /// 差し込んだ列の段が先頭に見える。
  func testReplacingInsertionsKeepsTheFirstVisibleSegment() throws {
    let removed = long("old", words: 40)
    let body = "head\n" + long("new") + "\n" + (0..<40).map { "line \($0)" }.joined(separator: "\n")
    let first = inserting(0..<removed.utf16.count, ofLine: 0, at: 0..<4, line: 1)
    let opened = try opened(body, source: [removed], first)
    let surface = opened.surface
    let wrap = try XCTUnwrap(surface.rows.wrap(ofLine: 1))
    XCTAssertGreaterThan(wrap.start(of: 3), 0, "前提: 差し込みの途中で始まる段")
    XCTAssertLessThan(wrap.start(of: 3).index, removed.utf16.count, "前提: 差し込みの途中で始まる段")
    surface.scroll(to: RowPosition(line: 1, offset: 3))
    _ = surface.snapshot()
    XCTAssertEqual(surface.viewport.top, RowPosition(line: 1, offset: 3), "前提")

    var second = inserting(0..<removed.utf16.count, ofLine: 0, at: 0..<0, line: 0)
    second.document.append(first.document.entries[0].row, first.document.spans)
    surface.setInsertedCharacters(second)
    _ = surface.snapshot()
    XCTAssertGreaterThan(surface.rows.segments(ofLine: 0), 1, "前提: 上の行の段が増えた")
    XCTAssertEqual(surface.viewport.top, RowPosition(line: 1, offset: 3), "差し込みの途中の段のまま")

    surface.setInsertedCharacters(InsertedCharacters())
    _ = surface.snapshot()
    XCTAssertEqual(surface.viewport.top, RowPosition(line: 1, offset: 0), "差し込んだ列の段")
  }

  /// どの差し込みも字を取っていない間に替わった出どころも、後からそこから字を取れば、替わった後の本文で折り返す。
  func testASourceRenewedWhileUnusedIsReadAfresh() throws {
    let opened = try opened("let a = 1\n", source: ["var"])
    let surface = opened.surface
    func place(_ removed: String) {
      let (used, unused) = (InsertedText(), InsertedText())
      _ = used.lines(["var"])
      _ = unused.lines([removed])
      surface.setPresentation(
        inline,
        rows: SurfaceRows(
          sources: [kept ?? used, unused],
          insertedCharacters: inserting(0..<3, ofLine: 0, at: 0..<1, line: 0)))
      kept = kept ?? used
    }
    var kept: InsertedText?
    place("short")
    let removed = long("old", words: 40)
    place(removed)
    var inserted = InsertedCharacters()
    inserted.document.append(
      InsertedCharacters.Row(line: 0, source: 1, sourceLine: 0),
      [InsertedCharacters.Span(columns: 0..<1, text: 0..<removed.utf16.count, style: 0)])
    surface.setInsertedCharacters(inserted)
    XCTAssertGreaterThan(surface.rows.segments(ofLine: 0), 3)
  }

  /// 同じ差し込みの押し直しは、縦の並びを作り直さない。
  func testPlacingTheSameInsertionsLeavesTheRowsAlone() throws {
    let inserted = inserting(0..<3, ofLine: 0, at: 0..<1, line: 0)
    let opened = try opened("let a = 1\n", source: ["var"], inserted)
    let version = opened.surface.rows.version
    opened.surface.setInsertedCharacters(inserted)
    XCTAssertEqual(opened.surface.rows.version, version)
  }

  /// 2 つのカーソルで同時に消し、1 つ目が行を継いで、2 つ目のカーソルの行と、差し込みのある次の行の行番号がずれても、どの行の
  /// 折り返しも、同じ本文と差し込みを一から置いた面と同じ。
  func testDeletingAtCursorsOnSeveralLinesKeepsTheWraps() throws {
    let removed = long("old", words: 40)
    let opened = try opened(
      ["head", "head", long("aaa"), long("bbb")].joined(separator: "\n"), source: [removed],
      inserting(0..<removed.utf16.count, ofLine: 0, at: 0..<3, line: 3))
    let surface = opened.surface
    let before = opened.document.text
    surface.inputScope {
      surface.editor.select(
        CursorList(Cursor(before.lineStart(1)), others: [Cursor(before.lineStart(2) + 5)]),
        reveal: .none)
    }
    surface.placed.view.deleteBackward(nil)
    XCTAssertEqual(opened.document.text.lineCount, 3, "前提: 行が 1 つ減った")
    let expected = try self.opened(
      text(opened.document), source: [removed], surface.rows.insertedCharacters.characters)
    for line in 0..<3 {
      XCTAssertEqual(
        surface.rows.wrap(ofLine: line), expected.surface.rows.wrap(ofLine: line), "行 \(line)")
    }
  }

  /// 契約に背く差し込みを見分ける。
  func testTheContractRejectsMalformedInsertions() throws {
    typealias Span = InsertedCharacters.Span
    typealias Row = InsertedCharacters.Row
    struct Case {
      let violation: RowsViolation
      var rows = [Row(line: 0, source: 0, sourceLine: 0)]
      var spans: [Span] = []
    }
    let cases = [
      Case(violation: .insertedCharacterRows, rows: [Row(line: 3, source: 0, sourceLine: 0)]),
      Case(
        violation: .insertedCharacterRows,
        rows: [Row(line: 1, source: 0, sourceLine: 0), Row(line: 1, source: 0, sourceLine: 0)]),
      Case(violation: .insertedCharacterSources, rows: [Row(line: 0, source: 1, sourceLine: 0)]),
      Case(violation: .insertedCharacterSources, rows: [Row(line: 0, source: 0, sourceLine: 2)]),
      Case(
        violation: .insertedCharacterColumns,
        spans: [
          Span(columns: 0..<4, text: 0..<1, style: 0), Span(columns: 3..<5, text: 1..<2, style: 0),
        ]),
      Case(
        violation: .insertedCharacterColumns,
        spans: [
          Span(columns: 2..<2, text: 0..<1, style: 0), Span(columns: 2..<5, text: 1..<2, style: 0),
        ]),
      Case(
        violation: .insertedCharacterColumns,
        spans: [
          Span(columns: 0..<1, text: 2..<4, style: 0), Span(columns: 3..<5, text: 1..<2, style: 0),
        ]),
      Case(
        violation: .insertedCharacterStyles, spans: [Span(columns: 0..<1, text: 0..<1, style: 1)]),
    ]
    for sample in cases {
      var inserted = InsertedCharacters()
      for row in sample.rows { inserted.document.append(row, sample.spans) }
      XCTAssertThrowsError(
        try MetalTextSurface.validate(inserted, lineCount: 3, sourceLines: [2], styles: 1)
      ) { XCTAssertEqual($0 as? RowsViolation, sample.violation) }
    }
  }
}
