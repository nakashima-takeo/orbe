import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 差し込みのある面に、打鍵・削除・改行（`\r` を含む）・複数カーソル・丸ごとの差し替え・undo・差し込みだけの置き直し・並びごとの
/// 置き直し（出どころの差し替えを含む）・幅の変更を乱数の順で当てても、差し込みはいつも行の中身に収まり、折り返しは、差し込みを
/// 継ぎ足した字列を全部の行で折り返し直したものと同じ。壊れると「ある順の操作でだけ」差し込みのある行の字が切れる・行が重なる・
/// 範囲の外を読んで落ちる。
extension SurfaceInsertedCharactersTests {
  private static let seeds: [UInt64] = [0x3d, 0x77, 0x1a5]

  func testRandomOperationsKeepTheWraps() throws {
    try run(seeds: Self.seeds.prefix(1), steps: 300)
  }

  func testRandomOperationsKeepTheWrapsAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    try run(seeds: Self.seeds, steps: 3000)
  }

  private func run(seeds: some Sequence<UInt64>, steps: Int) throws {
    for seed in seeds {
      var generator = SplitMix(seed: seed)
      let body = (0..<12).map { _ in line(&generator) }.joined(separator: "\n")
      let opened = try opened(body, source: [])
      var sources = [source(&generator), source(&generator)]
      place(opened, sources, &generator)
      for index in 0..<steps {
        let label = "seed 0x\(String(seed, radix: 16)) step \(index)"
        let passed = Fuzz.step(self, label) {
          let kind = Int.random(in: 0..<12, using: &generator)
          switch kind {
          case 0..<7: edit(opened, kind, &generator)
          case 7, 8:
            opened.surface.setInsertedCharacters(
              changed(opened.surface.rows.insertedCharacters.characters, opened, &generator))
          case 9:
            if Bool.random(using: &generator) { sources[0] = source(&generator) }
            place(opened, sources, &generator)
          case 10:
            let width = CGFloat(Int.random(in: 160...420, using: &generator))
            opened.surface.placeStateDidChange(size: CGSize(width: width, height: size.height))
          default:
            opened.surface.replaceAll(
              with: (0..<Int.random(in: 1...14, using: &generator)).map { _ in line(&generator) }
                .joined(separator: "\n"))
          }
          try assertWraps(opened, label)
        }
        guard passed else { return }
      }
    }
  }

  /// 左から右へ並ぶ字だけの断片。
  nonisolated static let leftToRight = [
    "word ", "日本語、", "(x) ", "\t", "identifier_", "👍🏽", "e\u{301}", "    ",
  ]

  func line(
    _ generator: inout SplitMix, of pieces: [String] = leftToRight + ["\u{202E}", "\r"]
  ) -> String {
    (0..<Int.random(in: 0..<24, using: &generator)).map { _ in
      pieces.randomElement(using: &generator)!
    }.joined()
  }

  private func source(_ generator: inout SplitMix) -> InsertedText {
    let source = InsertedText()
    _ = source.lines((0..<6).map { _ in line(&generator) })
    return source
  }

  /// 種類 `kind` の編集。
  private func edit(_ opened: Opened, _ kind: Int, _ generator: inout SplitMix) {
    let surface = opened.surface
    let text = opened.document.text
    /// `lower` 以上の位置（書記素の境）。
    let place = { (lower: Int, upper: Int, generator: inout SplitMix) in
      let offset = Int.random(in: lower...min(upper, text.length), using: &generator)
      return offset < text.length ? max(lower, text.grapheme(containing: offset).location) : offset
    }
    let start = place(0, .max, &generator)
    let end = kind < 3 ? start : place(start, start + 40, &generator)
    surface.selectedRange = NSRange(location: start, length: end - start)
    let typed = ["x", " ", "語", "\n", "\r", "\r\n", "long words here "]
    switch kind {
    case 0, 3, 4: surface.placed.view.insertText(typed.randomElement(using: &generator)!)
    case 1:
      let others = (0..<3).map { _ in Cursor(place(0, .max, &generator)) }
      surface.inputScope {
        surface.editor.select(CursorList(Cursor(start), others: others), reveal: .none)
      }
      surface.placed.view.insertText(typed.randomElement(using: &generator)!)
    case 2, 5: surface.placed.view.deleteBackward(nil)
    default: surface.placed.view.undoManager?.undo()
    }
  }

  /// 出どころを指す差し込んだ行と、文書の行・出どころの行への差し込みを、並びごと置く。
  private func place(
    _ opened: Opened, _ sources: [InsertedText], _ generator: inout SplitMix
  ) {
    let lineCount = opened.document.text.lineCount
    let texts = sources.map(\.rowSourceContent.text)
    let insertions = (0..<Int.random(in: 0..<4, using: &generator)).map { _ in
      Int.random(in: 0...lineCount, using: &generator)
    }.sorted().map { boundary in
      let lines = (0..<Int.random(in: 1..<4, using: &generator)).map { _ in
        InsertedLine(
          line: Int.random(in: 0..<6, using: &generator),
          source: Int.random(in: 0..<2, using: &generator), style: 0)
      }
      return RowInsertion(line: boundary, content: .lines(lines))
    }
    let inserted = InsertedCharacters(
      document: rows(opened.document.text, texts, &generator),
      sources: texts.map { rows($0, texts, &generator) })
    opened.surface.setPresentation(
      inline,
      rows: SurfaceRows(insertions: insertions, sources: sources, insertedCharacters: inserted))
  }

  /// 本文 `text` の行へ、出どころ `sources` から、見え方 `styles` 個のどれかで差し込む字。行の長さを超える付き先と字の範囲も
  /// 混ぜる。
  func rows(
    _ text: TextRope, _ sources: [TextRope], styles: Int = 1, _ generator: inout SplitMix
  ) -> InsertedCharacters.Rows {
    var rows = InsertedCharacters.Rows()
    for line in 0..<text.lineCount where Bool.random(using: &generator) {
      let source = Int.random(in: 0..<sources.count, using: &generator)
      let sourceLine = Int.random(in: 0..<sources[source].lineCount, using: &generator)
      let sourceLength = sources[source].contentRange(ofRow: sourceLine).length
      var spans: [InsertedCharacters.Span] = []
      var (column, from) = (Int.random(in: 0..<6, using: &generator), 0)
      while column <= text.contentRange(ofRow: line).length + 2, spans.count < 6 {
        let isWide = Int.random(in: 0..<3, using: &generator) == 0
        let end = column + Int.random(in: 0..<(isWide ? 60 : 5), using: &generator)
        let start = from + Int.random(in: 0..<4, using: &generator)
        let isLong = Int.random(in: 0..<3, using: &generator) == 0
        from = start + Int.random(in: 0..<(isLong ? 120 : 12), using: &generator)
        guard from <= sourceLength + 2 else { break }
        let style = styles == 1 ? 0 : Int.random(in: 0..<styles, using: &generator)
        spans.append(
          InsertedCharacters.Span(columns: column..<end, text: start..<from, style: style))
        column = max(end, column + 1) + Int.random(in: 0..<9, using: &generator)
      }
      rows.append(
        InsertedCharacters.Row(line: line, source: source, sourceLine: sourceLine), spans)
    }
    return rows
  }

  /// 差し込み `inserted` の一部の行だけを、新しい差し込みに替えたもの。
  private func changed(
    _ inserted: InsertedCharacters, _ opened: Opened, _ generator: inout SplitMix
  ) -> InsertedCharacters {
    let sources = opened.surface.inserted.map(\.content.text)
    func mixed(_ old: InsertedCharacters.Rows, _ text: TextRope) -> InsertedCharacters.Rows {
      let new = rows(text, sources, &generator)
      var result = InsertedCharacters.Rows()
      for line in 0..<text.lineCount {
        let from = Int.random(in: 0..<4, using: &generator) == 0 ? new : old
        guard let entry = from.entries.first(where: { $0.row.line == line }) else { continue }
        let spans = from.spans[entry.spans]
        // 行の終わりに収めた付き先は、始まりが重なりうる（置けるのは重ならないものだけ）。
        guard Set(spans.map(\.columns.lowerBound)).count == spans.count else { continue }
        result.append(entry.row, spans)
      }
      return result
    }
    return InsertedCharacters(
      document: mixed(inserted.document, opened.document.text),
      sources: sources.indices.map { index in
        mixed(
          inserted.sources.indices.contains(index) ? inserted.sources[index] : .init(),
          sources[index])
      })
  }

  /// 差し込みが行の中身に収まり、どの行の折り返しも、字を継ぎ足した字列を折り返したものと同じ。
  private func assertWraps(_ opened: Opened, _ label: String) throws {
    let surface = opened.surface
    let wrapping = try XCTUnwrap(surface.rows.wrapping, label)
    let metrics = surface.wrapMetrics(width: wrapping.width, tabWidth: wrapping.tabWidth)
    let placed = surface.rows.insertedCharacters.characters
    let sources = surface.inserted.map(\.content.text)
    let text = opened.document.text
    let wrap = { (rows: InsertedCharacters.Rows?, line: Int, text: TextRope) -> WrappedLine? in
      let units = self.shown(rows, line: line, in: text, sources, label)
      return LineWrap.wrap(
        LineShaper.display(LineShaper.Source(head: units, length: units.count)), metrics)
    }
    XCTAssertEqual(wrapping.lines.lineCount, text.lineCount, label)
    for line in 0..<text.lineCount {
      XCTAssertEqual(
        wrapping.lines.wrap(ofLine: line), wrap(placed.document, line, text), "\(label): 行 \(line)")
    }
    for (index, ref) in surface.rows.insertedSources.enumerated() {
      guard let ref else { continue }
      let rows = placed.sources.indices.contains(ref.source) ? placed.sources[ref.source] : nil
      XCTAssertEqual(
        wrapping.inserted.wrap(ofLine: index), wrap(rows, ref.line, sources[ref.source]),
        "\(label): 差し込んだ行 \(index)")
    }
    var settled = surface.rows
    settled.setWrapping(wrapping)
    XCTAssertEqual(surface.rows.heights, settled.heights, "\(label): 塊の高さ")
  }

  /// 本文 `text` の行 `line` に、差し込み `rows` を後ろのものから順に継ぎ足した字列。
  private func shown(
    _ rows: InsertedCharacters.Rows?, line: Int, in text: TextRope, _ sources: [TextRope],
    _ label: String
  ) -> ContiguousArray<UInt16> {
    var units = text.units(in: text.contentRange(ofRow: line))
    guard let rows, let entry = rows.entries.first(where: { $0.row.line == line }) else {
      return units
    }
    let origin = sources[entry.row.source]
    let content = origin.contentRange(ofRow: entry.row.sourceLine)
    let length = units.count
    for span in rows.spans[entry.spans].reversed() {
      XCTAssertLessThanOrEqual(span.columns.upperBound, length, "\(label): 付き先が行に収まる")
      XCTAssertLessThanOrEqual(span.text.upperBound, content.length, "\(label): 字が行に収まる")
      units.insert(
        contentsOf: origin.units(
          in: NSRange(location: content.location + span.text.lowerBound, length: span.text.count)),
        at: span.columns.lowerBound)
    }
    return units
  }
}
