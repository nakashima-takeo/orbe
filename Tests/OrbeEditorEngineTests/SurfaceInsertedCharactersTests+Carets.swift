import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 差し込みのある行のキャレットの位置——x から求めた位置と、↑↓ が止まる段。壊れると、差し込みの頭が段の頭に来た行で ↓ が同じ
/// 段から進まない・差し込んだ字だけの段で、見えないキャレットが止まる・クリックした所と離れた字にキャレットが立つ。
extension SurfaceInsertedCharactersTests {
  /// キャレットの立つ所 1 つ。
  private struct Place: Equatable {
    var row: Int
    var segment: Int
    var x: CGFloat
    var cursor: Cursor
  }

  /// 乱数の本文と差し込みの、左から右へ並ぶ字だけの面。
  private func random(_ generator: inout SplitMix) throws -> Opened {
    let body = (0..<6).map { _ in line(&generator, of: Self.leftToRight) }.joined(separator: "\n")
    let source = InsertedText()
    _ = source.lines((0..<6).map { _ in line(&generator, of: Self.leftToRight) })
    let opened = try open(body, name: "a.txt", size: size)
    _ = host(opened, size: size)
    let inserted = InsertedCharacters(
      document: rows(opened.document.text, [source.rowSourceContent.text], &generator))
    opened.surface.setPresentation(
      inline, rows: SurfaceRows(sources: [source], insertedCharacters: inserted))
    return opened
  }

  /// 行 `row` で、書記素の境と付きのすべての組について、キャレットの立つ所。
  private func places(_ opened: Opened, row: Int) throws -> [Place] {
    let env = try XCTUnwrap(opened.surface.bodySite.editingEnvironment())
    let content = env.text.contentRange(ofRow: row)
    var offsets = [content.location]
    while let last = offsets.last, last < NSMaxRange(content) {
      offsets.append(NSMaxRange(env.text.grapheme(containing: last)))
    }
    return offsets.flatMap { offset in
      [true, false].map { upstream in
        let place = env.geometry.place(
          ofColumn: offset - content.location, row: row, upstream: upstream)
        return Place(
          row: row, segment: place.segment, x: place.x, cursor: Cursor(offset, upstream: upstream))
      }
    }
  }

  /// ある段の x から求めた位置は、その段にキャレットの立つ所があれば、その段の、x にいちばん近い所に立つ。
  func testThePositionFoundByXIsTheNearestPlaceInTheSegment() throws {
    var generator = SplitMix(seed: 0x61)
    var checked = 0
    for round in 0..<40 {
      let opened = try random(&generator)
      let env = try XCTUnwrap(opened.surface.bodySite.editingEnvironment())
      for row in 0..<env.text.lineCount {
        let places = try places(opened, row: row)
        let start = env.text.lineStart(row)
        for segment in 0..<env.rows.segments(ofLine: row) {
          let own = places.filter { $0.segment == segment }
          guard !own.isEmpty else { continue }
          for x in stride(from: CGFloat(-3), to: size.width, by: 5.3) {
            let found = env.geometry.column(atX: x, row: row, segment: segment)
            let place = env.geometry.place(
              ofColumn: found.column, row: row, upstream: found.upstream)
            let label = "回 \(round) の行 \(row) の段 \(segment) の x \(x): \(found)"
            XCTAssertEqual(place.segment, segment, label)
            XCTAssertTrue(places.contains { $0.cursor.position == start + found.column }, label)
            XCTAssertEqual(
              abs(place.x - x), own.map { abs($0.x - x) }.min() ?? 0, accuracy: 0.51, label)
            checked += 1
          }
        }
      }
    }
    XCTAssertGreaterThan(checked, 5000, "前提: 差し込みのある段を多く確かめる")
  }

  /// 上下の移動が止まる段——本文の字のある段と、字の無い行ではキャレットの立つ段——ごとの、乱数で選んだキャレットの立つ所と、
  /// 差し込んだ字だけの段の数。
  private func stops(
    _ opened: Opened, _ generator: inout SplitMix
  ) throws -> (places: [Place], skipped: Int) {
    let env = try XCTUnwrap(opened.surface.bodySite.editingEnvironment())
    var (stops, skipped) = ([Place](), 0)
    for row in 0..<env.text.lineCount {
      let length = env.text.contentRange(ofRow: row).length
      let places = try places(opened, row: row)
      for segment in 0..<env.rows.segments(ofLine: row) {
        let columns = env.rows.columns(ofSegment: segment, line: row)
        let isBlank = length == 0 && segment == env.rows.segments(ofLine: row) - 1
        guard isBlank || columns.head < columns.tail ?? length else {
          skipped += 1
          continue
        }
        stops.append(
          try XCTUnwrap(places.filter { $0.segment == segment }.randomElement(using: &generator)))
      }
    }
    return (stops, skipped)
  }

  /// `place` から `command` を送った後の、カーソルごとの行と段。
  private func moved(
    _ opened: Opened, from place: Place, _ command: EditCommand
  ) throws -> [[Int]] {
    let editor = opened.surface.editor
    opened.surface.inputScope { editor.select(CursorList(place.cursor), reveal: .none) }
    editor.perform(command)
    let env = try XCTUnwrap(opened.surface.bodySite.editingEnvironment())
    return editor.state.cursors.all.map { cursor in
      let row = env.text.row(containing: cursor.position)
      let place = env.geometry.place(
        ofColumn: cursor.position - env.text.lineStart(row), row: row, upstream: cursor.upstream)
      return [row, place.segment]
    }
  }

  /// ↑↓ は、本文の字のある段（字の無い行ではキャレットの立つ段）を 1 つずつ進み、差し込んだ字だけの段を飛ばす。
  func testVerticalMovesStopAtEverySegmentWithText() throws {
    var generator = SplitMix(seed: 0x62)
    var skipped = 0
    for round in 0..<80 {
      let opened = try random(&generator)
      let stops = try stops(opened, &generator)
      skipped += stops.skipped
      for (upper, lower) in zip(stops.places, stops.places.dropFirst()) {
        let label = "回 \(round): \(upper) と \(lower)"
        XCTAssertEqual(
          try moved(opened, from: lower, .move(.up, extending: false)),
          [[upper.row, upper.segment]], "↑ \(label)")
        XCTAssertEqual(
          try moved(opened, from: upper, .move(.down, extending: false)),
          [[lower.row, lower.segment]], "↓ \(label)")
      }
      let (first, last) = try (XCTUnwrap(stops.places.first), XCTUnwrap(stops.places.last))
      _ = try moved(opened, from: last, .move(.down, extending: false))
      XCTAssertEqual(
        opened.surface.caretLocation, opened.document.text.length, "最後の段の ↓ は文書の末尾")
      _ = try moved(opened, from: first, .move(.up, extending: false))
      XCTAssertEqual(opened.surface.caretLocation, 0, "先頭の段の ↑ は文書の先頭")
    }
    XCTAssertGreaterThan(skipped, 10, "前提: 差し込んだ字だけの段がある")
  }

  /// ⌥⌘↑↓ は、↑↓ を繰り返して本文の位置が初めて変わる段へカーソルを足す——差し込みの前と後ろは、本文では同じ位置。
  func testAddingACursorPassesThePlacesAtTheSamePosition() throws {
    var generator = SplitMix(seed: 0x64)
    var passed = 0
    for round in 0..<80 {
      let opened = try random(&generator)
      let stops = try stops(opened, &generator).places
      for (index, origin) in stops.enumerated() {
        for step in [1, -1] {
          var expected = [[origin.row, origin.segment]]
          _ = try moved(opened, from: origin, .cancel)
          for next in stride(from: index + step, to: step > 0 ? stops.count : -1, by: step) {
            opened.surface.editor.perform(.move(step > 0 ? .down : .up, extending: false))
            guard opened.surface.caretLocation == origin.cursor.position else {
              expected.append([stops[next].row, stops[next].segment])
              break
            }
            passed += 1
          }
          XCTAssertEqual(
            try moved(opened, from: origin, .insertCursor(below: step > 0)), expected,
            "回 \(round) の向き \(step): \(origin)")
        }
      }
    }
    XCTAssertGreaterThan(passed, 3, "前提: 1 段動いても、本文の位置が変わらない所がある")
  }

  /// ページ送りは、差し込んだ字だけの段に着けば、進む向きの次の、本文の字のある段へ進む——1 ページより長い差し込みも越える。
  func testPagingPassesAnInsertionLongerThanThePage() throws {
    let removed = long("old", words: 200)
    let body = "head\nabcdef\n" + (0..<40).map { "line \($0)" }.joined(separator: "\n")
    let opened = try opened(
      body, source: [removed], inserting(0..<removed.utf16.count, ofLine: 0, at: 3..<3, line: 1))
    let surface = opened.surface
    let last = surface.rows.segments(ofLine: 1) - 1
    let pageLines = try XCTUnwrap(surface.bodySite.editingEnvironment()).pageLines
    XCTAssertGreaterThan(last, pageLines + 1, "前提: 差し込みは 1 ページより長い")
    let segment = {
      surface.rows.segment(
        ofColumn: surface.caretLocation - 5, line: 1,
        upstream: surface.editor.state.cursors.primary.upstream)
    }
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.editor.perform(.move(.pageDown, extending: false))
    XCTAssertEqual([surface.caretLocation, segment()], [8, last], "差し込みの後ろ")
    surface.editor.perform(.move(.pageUp, extending: false))
    XCTAssertEqual([surface.caretLocation, segment()], [5, 0], "差し込みのある行の頭")
  }

  /// 折り返す差し込み（行 0 の列 3 の前）を置いた面。
  private func longInsertion(_ body: String) throws -> Opened {
    let removed = long("old", words: 40)
    let opened = try opened(
      body, source: [removed], inserting(0..<removed.utf16.count, ofLine: 0, at: 3..<3, line: 0))
    XCTAssertGreaterThan(opened.surface.rows.segments(ofLine: 0), 4, "前提: 差し込みだけの段が並ぶ")
    return opened
  }

  /// ⌘→ は、段の途中から始まって折り返す差し込みの前で止まり、もう一度で行末へ。⌘← は、差し込みの終わる段の最初の本文の字の前で
  /// 止まり、もう一度で行頭へ。
  func testCommandArrowsStopAroundAnInsertion() throws {
    let opened = try longInsertion("abcdef\n")
    let editor = opened.surface.editor
    var caret: Cursor { editor.state.cursors.primary }
    opened.surface.selectedRange = NSRange(location: 1, length: 0)
    editor.perform(.move(.end, extending: false))
    XCTAssertEqual(caret, Cursor(3, upstream: true), "差し込みの前")
    editor.perform(.move(.end, extending: false))
    XCTAssertEqual(caret, Cursor(6), "行末")
    editor.perform(.move(.home, extending: false))
    XCTAssertEqual(caret, Cursor(3), "差し込みの後ろ")
    editor.perform(.deleteToLineEnd)
    XCTAssertEqual(text(opened.document), "abc\n")
    editor.perform(.move(.home, extending: false))
    XCTAssertEqual(caret, Cursor(0), "行頭")
    editor.perform(.deleteToLineEnd)
    XCTAssertEqual(text(opened.document), "\n")
  }

  /// 段の端までの削除は、⌘→ / ⌘← と同じく、差し込みの前と後ろまで。
  func testDeletingToTheSegmentEndsStopsAroundAnInsertion() throws {
    for (caret, command, expected) in [
      (1, EditCommand.deleteToLineEnd, "adef\n"), (5, .deleteToLineStart, "abcf\n"),
    ] {
      let opened = try longInsertion("abcdef\n")
      opened.surface.selectedRange = NSRange(location: caret, length: 0)
      opened.surface.editor.perform(command)
      XCTAssertEqual(text(opened.document), expected, "\(command)")
    }
  }

  /// 行の終わりの差し込みの前では、⌘→ は 1 回で行末——差し込みの後ろ——へ。そこからの ⌘← は行頭へ、⌘⌫ は行頭まで。
  func testCommandArrowsPassATrailingInsertion() throws {
    let opened = try longInsertion("abc\nnext\n")
    let editor = opened.surface.editor
    var caret: Cursor { editor.state.cursors.primary }
    opened.surface.selectedRange = NSRange(location: 1, length: 0)
    editor.perform(.move(.end, extending: false))
    XCTAssertEqual(caret, Cursor(3), "行末の差し込みの後ろ")
    XCTAssertEqual(
      opened.surface.rows.segment(ofColumn: 3, line: 0),
      opened.surface.rows.segments(ofLine: 0) - 1, "前提: 差し込んだ字だけの段に立つ")
    editor.perform(.move(.home, extending: false))
    XCTAssertEqual(caret, Cursor(0))
    editor.perform(.move(.end, extending: false))
    editor.perform(.deleteToLineStart)
    XCTAssertEqual(text(opened.document), "\nnext\n")
  }

  /// → は差し込みを 1 回で越え、差し込みの列で打った字は、差し込みの前に立っていても後ろに入る。
  func testTypingAtAnInsertionGoesBehindIt() throws {
    let opened = try opened(
      "abcdef\n", source: ["XYZ"], inserting(0..<3, ofLine: 0, at: 3..<3, line: 0))
    let editor = opened.surface.editor
    opened.surface.selectedRange = NSRange(location: 2, length: 0)
    editor.perform(.move(.right, extending: false))
    XCTAssertEqual(editor.state.cursors.primary, Cursor(3))
    editor.perform(.move(.right, extending: false))
    XCTAssertEqual(editor.state.cursors.primary, Cursor(4))
    opened.surface.inputScope {
      editor.select(CursorList(Cursor(3, upstream: true)), reveal: .none)
    }
    editor.perform(.insert("n"))
    XCTAssertEqual(text(opened.document), "abcndef\n")
    XCTAssertEqual(
      opened.surface.rows.insertedCharacters.characters,
      inserting(0..<3, ofLine: 0, at: 3..<4, line: 0), "差し込みは打った字の前のまま")
  }

  /// 折り返さない面では、キャレットの立つ側が見えるところまで横に送る。
  func testRevealingACaretShowsTheSideItStandsOn() throws {
    let removed = long("old", words: 40)
    let opened = try open("abcdef\n", name: "a.txt", size: size, wraps: false)
    _ = host(opened, size: size)
    let source = InsertedText()
    _ = source.lines([removed])
    let surface = opened.surface
    surface.setPresentation(
      inline,
      rows: SurfaceRows(
        sources: [source],
        insertedCharacters: inserting(0..<removed.utf16.count, ofLine: 0, at: 3..<3, line: 0)))
    func reveal(_ cursor: Cursor) {
      surface.inputScope { surface.editor.select(CursorList(cursor), reveal: .minimal) }
      _ = surface.snapshot()
    }
    reveal(Cursor(3))
    XCTAssertGreaterThan(surface.hiddenColumns, 40, "差し込みの後ろ")
    reveal(Cursor(3, upstream: true))
    XCTAssertLessThanOrEqual(surface.hiddenColumns, 3, "差し込みの前")
  }
}
