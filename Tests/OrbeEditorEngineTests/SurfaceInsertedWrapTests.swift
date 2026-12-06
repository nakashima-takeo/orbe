import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 折り返す面の差し込んだ行（インラインの diff の削除行）——本文と同じ決まり・同じ幅で段に折り返し、行の地は全部の段に、
/// 番号と記号は 1 段目にだけ出る。折り返すかは、本文と差し込んだ行が指す出どころの行の合計で決まり、本文と差し込んだ行は
/// いつも揃って折り返すか、揃って折り返さない。壊れると、長い削除行の右が隠れる・削除行の下の行が重なる・削除行の続きの段に
/// 番号が重なる・窓の幅を変えると削除行の途中を読んでいた位置が飛ぶ・大きな diff で本文だけが折り返す・古い側が替わった後も
/// 削除行が前の中身の段の数で並ぶ・削除行の塊の間だけが置き直されると、両隣や間の削除行が別の行の段の数で並び、字が切れるか
/// 空の段が出る・消したファイルの diff を途中までスクロールすると削除行が描かれない。
@MainActor
final class SurfaceInsertedWrapTests: EngineTestCase {
  private let size = CGSize(width: 420, height: 300)
  private let red = NSColor(srgbRed: 0.5, green: 0, blue: 0, alpha: 1)
  private let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

  /// インラインの diff の構成——番号 2 列・記号の列 18・型 0（地・記号）。
  private var inline: SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, signWidth: 18, showsMarks: false,
      lineStyles: [LineStyle(background: .color(red), sign: "+", signColor: blue)])
  }

  /// 語が並ぶ長い行。
  private func long(_ tag: String, words: Int = 40) -> String {
    (0..<words).map { "\(tag)\($0)" }.joined(separator: " ")
  }

  /// 本文 `body` を開き、行 `line` の前に出どころの行 `removed`（型 0）の差し込みを置いた面。
  private func opened(
    _ body: String, removed: [String], at line: Int = 1
  ) throws -> Opened {
    let opened = try open(body, name: "a.txt", size: size)
    _ = host(opened, size: size)
    let source = InsertedText()
    let lines = source.lines(removed, style: 0)
    opened.surface.setPresentation(
      inline,
      rows: SurfaceRows(
        insertions: [RowInsertion(line: line, content: .lines(lines + [InsertedLine(style: 0)]))],
        sources: [source]))
    _ = opened.surface.snapshot()
    return opened
  }

  /// 削除行は、本文の行と同じ決まり・同じ幅で段に分かれ（同じ中身なら同じ段の始まりと字下げ）、塊の高さは段の合計。何も
  /// 指さない差し込んだ行は 1 段。面は横の範囲を持たない。
  func testRemovedLinesWrapLikeTheBody() throws {
    let line = "  " + long("w")
    let opened = try opened("\(line)\nshort\n", removed: [line])
    let rows = opened.surface.rows
    let body = try XCTUnwrap(rows.wrap(ofLine: 0), "前提: 本文の行は折り返す")
    let removed = try XCTUnwrap(rows.wrap(ofInserted: 0, inBlock: 0), "削除行も折り返す")
    XCTAssertEqual(removed, body, "同じ中身の行は同じ段")
    XCTAssertGreaterThan(removed.indent, 0, "続きの段は行頭の空白の幅だけ字下げ")
    XCTAssertEqual(rows.segments(ofInserted: 1, inBlock: 0), 1, "詰め物は 1 段")
    XCTAssertEqual(
      rows.heights[0], Double(removed.segments + 1) * Double(opened.surface.config.lineHeight))
    XCTAssertEqual(opened.surface.scrollState().limits.maximum.x, 0, "横の範囲を持たない")
    XCTAssertNotNil(opened.surface.drawn.rows.wrap(ofInserted: 0, inBlock: 0), "描画スレッドにも届く")
  }

  /// 折り返すかは、本文と、差し込んだ行が指す出どころの行の UTF-8 のバイト数の合計で決まる。合計が上限を超える並びを置けば、
  /// 本文も差し込んだ行も折り返さず、合計が上限以下の並びに置き直せば、どちらも折り返す。数えるのは指している行だけで、
  /// 離れた 2 つの変更区間の削除行の間にある、指していない行は数えない。
  func testTheLimitCountsTheBodyAndTheRemovedLines() throws {
    let line = long("w")
    let huge = String(repeating: "x", count: Self.wrapLimit)
    let opened = try opened("\(line)\nshort\n", removed: [huge, line])
    let surface = opened.surface
    XCTAssertNil(surface.rows.wrapping, "本文と削除行の合計が上限を超える")
    let source = InsertedText()
    let lines = source.lines([line, huge, line], style: 0)
    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 0, content: .lines([lines[0]])),
          RowInsertion(line: 1, content: .lines([lines[2]])),
        ], sources: [source]))
    XCTAssertNotNil(surface.rows.wrap(ofLine: 0), "指す行の合計が上限以下なら本文も折り返す")
    XCTAssertNotNil(surface.rows.wrap(ofInserted: 0, inBlock: 0), "削除行も折り返す")
    XCTAssertNotNil(surface.rows.wrap(ofInserted: 0, inBlock: 1), "2 つ目の区間の削除行も折り返す")
  }

  /// 削除行の段の数は、いま指している出どころの行の中身で決まる。次のどちらの場合も、削除行は置き直した後の中身で折り返し
  /// 直り、すぐ下の文書の行は、その段の数だけ下に来る。一つは、出どころは同じで、その本文の別の行を指す並びに置き直す場合。
  /// もう一つは、指す行の番号は同じで、出どころが別のものに替わる場合（古い側の本文だけが替わり、行差分の形が同じ diff）。
  func testRemovedLinesFollowTheSourceLinesTheyPointAt() throws {
    let opened = try open("short\n", name: "a.txt", size: size)
    _ = host(opened, size: size)
    let surface = opened.surface
    let lineHeight = Double(surface.config.lineHeight)
    let source = InsertedText()
    let lines = source.lines([long("w"), "gone"], style: 0)
    let rows = { (line: InsertedLine, source: InsertedText) in
      SurfaceRows(insertions: [RowInsertion(line: 0, content: .lines([line]))], sources: [source])
    }
    surface.setPresentation(inline, rows: rows(lines[0], source))
    let wrapped = try XCTUnwrap(surface.rows.wrap(ofInserted: 0, inBlock: 0), "前提: 長い削除行は折り返す")
    let tall = Double(wrapped.segments) * lineHeight
    XCTAssertEqual(surface.rows.y(ofLine: 0), tall)
    surface.setRows(rows(lines[1], source))
    XCTAssertEqual(surface.rows.y(ofLine: 0), lineHeight, "短い行を指す削除行は 1 段")
    surface.setRows(rows(lines[0], source))
    XCTAssertEqual(surface.rows.y(ofLine: 0), tall, "長い行を指し直した削除行は、初めに置いたときと同じ段の数に戻る")
    let replaced = InsertedText()
    surface.setRows(rows(replaced.lines(["gone"], style: 0)[0], replaced))
    XCTAssertEqual(
      surface.rows.y(ofLine: 0), lineHeight, "出どころが替わった削除行は、指す行の番号が同じでも、新しい出どころの中身の段の数になる")
    withExtendedLifetime(source) {}
  }

  /// 削除行の塊の間の行だけが替わる並び・間に行が増える並びに置き直しても、どの削除行も、同じ並びを初めて置いた面と同じ
  /// 段に折り返す（替わらない先頭と末尾の行の折り返しは、その行のもののまま）。
  func testReplacingRemovedLinesInTheMiddleOfABlockWrapsEachLikeAFreshPlacement() throws {
    let source = InsertedText()
    let removed = source.lines(
      [
        long("a", words: 50), "b", long("c", words: 90), long("x", words: 30),
        long("y", words: 130),
      ], style: 0)
    let (a, b, c, x, y) = (removed[0], removed[1], removed[2], removed[3], removed[4])
    let rows = { (lines: [InsertedLine]) in
      SurfaceRows(insertions: [RowInsertion(line: 1, content: .lines(lines))], sources: [source])
    }
    let placed = { (lines: [InsertedLine]) throws -> RowLayout in
      let opened = try self.open("one\ntwo\n", name: "a.txt", size: self.size)
      _ = self.host(opened, size: self.size)
      opened.surface.setPresentation(self.inline, rows: rows(lines))
      return opened.surface.rows
    }
    let wraps = { (rows: RowLayout, count: Int) in
      (0..<count).map { rows.wrap(ofInserted: $0, inBlock: 0) }
    }
    let opened = try open("one\ntwo\n", name: "a.txt", size: size)
    _ = host(opened, size: size)
    let surface = opened.surface
    surface.setPresentation(inline, rows: rows([a, b, c]))
    for lines in [[a, x, c], [a, x, y, c]] {
      surface.setRows(rows(lines))
      let expected = try placed(lines)
      XCTAssertEqual(
        Set(wraps(expected, lines.count).map { $0?.segments ?? 1 }).count, lines.count,
        "前提: 削除行ごとに段の数が違う")
      XCTAssertEqual(
        wraps(surface.rows, lines.count), wraps(expected, lines.count), "\(lines.count) 行")
      XCTAssertEqual(surface.rows.y(ofLine: 1), expected.y(ofLine: 1), "\(lines.count) 行: 塊の高さ")
    }
  }

  /// 窓の幅を変えると、削除行の途中の段を先頭に読んでいても、その段の頭の字が先頭に見える段に残る。
  func testResizingKeepsTheFirstVisibleCharacterOfARemovedLine() throws {
    let body = (0..<30).map { "line \($0)" }.joined(separator: "\n")
    let removed = (0..<6).map { long("r\($0)x", words: 60) }
    let opened = try opened(body, removed: removed, at: 20)
    let surface = opened.surface
    let rows = surface.rows
    let target = LineRow(line: 20, offset: -5, segment: 2)
    surface.scroll(to: rows.position(ofLineRow: target))
    _ = surface.snapshot()
    let top = surface.lineRow(of: surface.viewport.top)
    XCTAssertEqual(top, target, "前提: 削除行の 3 段目が先頭")
    let head = try XCTUnwrap(rows.wrap(of: top)).start(of: top.segment)
    surface.placeStateDidChange(
      size: CGSize(width: 340, height: size.height), scale: 2, visible: false)
    _ = surface.snapshot()
    let now = surface.lineRow(of: surface.viewport.top)
    XCTAssertEqual([now.line, now.offset], [top.line, top.offset], "同じ削除行")
    XCTAssertEqual(
      surface.rows.wrap(of: now)?.segment(containing: head), now.segment, "読んでいた字の段が先頭")
    XCTAssertGreaterThan(now.segment, top.segment, "前提: 狭くなって段が増えた")
  }

  /// 折り返した削除行の地は全部の段に出て、記号と出どころの行の番号は 1 段目にだけ出る。
  func testARemovedLineShowsItsGroundOnEverySegmentAndItsGearOnTheFirst() throws {
    let opened = try opened("short\n", removed: [long("w")], at: 0)
    let surface = opened.surface
    let wrap = try XCTUnwrap(surface.rows.wrap(ofInserted: 0, inBlock: 0))
    XCTAssertGreaterThanOrEqual(wrap.segments, 2)
    let shot = try pixelShot(opened)
    let config = surface.config
    let layout = surface.surfaceLayout
    let middle = { (segment: Int) in config.topInset + (CGFloat(segment) + 0.5) * config.lineHeight
    }
    func inked(_ x: ClosedRange<CGFloat>, _ y: CGFloat, _ test: ([Int]) -> Bool) -> Bool {
      stride(from: x.lowerBound, to: x.upperBound, by: 0.5).contains { test(shot.rgb($0, y)) }
    }
    let isRed = { (rgb: [Int]) in abs(rgb[0] - 128) <= 2 && rgb[1] < 4 && rgb[2] < 4 }
    let sign = (layout.column - 18)...layout.column
    let other = 0...(layout.gutter.other ?? 0)
    let number = { (rgb: [Int]) in rgb[1] > 60 }
    for segment in 0..<wrap.segments {
      XCTAssertTrue(isRed(shot.rgb(0.5, middle(segment))), "段 \(segment) に地")
      XCTAssertEqual(inked(sign, middle(segment)) { $0[2] > 150 }, segment == 0, "段 \(segment) の記号")
      XCTAssertEqual(inked(other, middle(segment), number), segment == 0, "段 \(segment) の番号")
    }
    let text = (layout.text.minX + 1)...(layout.text.minX + 60)
    XCTAssertTrue(inked(text, middle(1)) { $0[1] > 60 }, "続きの段に字")
  }

  /// 削除行の塊の途中までスクロールしても、見えている削除行の地と字は、先頭に見える段から描かれる（消したファイルの diff は、
  /// 全部の行が 1 つの塊になる）。
  func testRemovedLinesInsideAScrolledBlockAreDrawnFromTheFirstVisibleSegment() throws {
    let removed = (0..<40).map { long("r\($0)x", words: 30) }
    let opened = try opened("end\n", removed: removed, at: 0)
    let surface = opened.surface
    let target = LineRow(line: 0, offset: -21, segment: 1)
    surface.scroll(to: surface.rows.position(ofLineRow: target))
    _ = surface.snapshot()
    XCTAssertEqual(surface.lineRow(of: surface.viewport.top), target, "前提: 塊の途中の削除行の 2 段目が先頭")
    let shot = try pixelShot(opened)
    let config = surface.config
    let layout = surface.surfaceLayout
    let text = (layout.text.minX + 1)...(layout.text.minX + 60)
    for row in 0..<8 {
      let y = config.topInset + (CGFloat(row) + 0.5) * config.lineHeight
      let rgb = shot.rgb(0.5, y)
      XCTAssertTrue(abs(rgb[0] - 128) <= 2 && rgb[1] < 4 && rgb[2] < 4, "見えている段 \(row) に地")
      XCTAssertTrue(
        stride(from: text.lowerBound, to: text.upperBound, by: 0.5).contains {
          shot.rgb($0, y)[1] > 60
        }, "見えている段 \(row) に字")
    }
  }
}
