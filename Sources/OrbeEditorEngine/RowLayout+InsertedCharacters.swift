import Foundation
import OrbeEditorCore

/// 縦の並びが持つ、行の中へ差し込む字（→ `InsertedCharacters`）と、字を取る出どころの本文。どの差し込みも、付き先と字の範囲を
/// 行の中身に収めてある。行に差し込みを継ぎ足した列（描く字の列）を作るのは、ここだけ。
///
/// 行は、`source` が nil なら文書の行、番号ならその出どころの行。
struct PlacedInsertedCharacters: Sendable {
  /// 字を取る出どころ 1 つ。`id` は、出どころが替わるたびに新しい番号になる。
  struct Source: Sendable {
    let id: Int
    let text: TextRope
  }

  private(set) var characters = InsertedCharacters()
  private(set) var sources: [Source] = []
  /// 置き直した回数。
  private(set) var placements = 0
  private var lastSourceID = 0

  /// 差し込み `next` を置く。`changes` は前と違う行、`texts` は並びの出どころの本文、`renewed` は前と別のものに替わった出どころ
  /// の添字、`text` は文書の本文。
  mutating func place(
    _ next: InsertedCharacters, _ changes: InsertedCharacters.Changes, in text: TextRope,
    sources texts: [TextRope], renewed: IndexSet
  ) {
    placements += 1
    characters = next
    guard !next.isEmpty else { return sources = [] }
    sources = texts.indices.map { index in
      if index < sources.count, !renewed.contains(index) { return sources[index] }
      lastSourceID += 1
      return Source(id: lastSourceID, text: texts[index])
    }
    _ = fit(changes.document, of: nil, in: text)
    for (source, lines) in changes.sources.enumerated() where source < sources.count {
      _ = fit(lines, of: source, in: sources[source].text)
    }
  }

  /// 面自身の編集の束（束の前の本文 `before` の座標で、重ならない昇順）でずらす。差し込みが変われば true。
  mutating func track(through edits: [TextEdit], in before: TextRope) -> Bool {
    !characters.document.isEmpty && characters.track(through: edits, in: before)
  }

  /// 面自身の編集の束を当てた後の本文 `text` で、編集した行の差し込みを行の中身に収める。差し込みが変われば true。
  mutating func fit(after edits: [TextEdit], in text: TextRope) -> Bool {
    guard !characters.document.isEmpty else { return false }
    var (shift, changed) = (0, false)
    for edit in edits {
      let start = edit.range.location + shift
      let last = text.row(containing: start + edit.replacement.count)
      let lines = characters.insertedLines(in: text.row(containing: start)..<last + 1, of: nil)
      if fit(lines, of: nil, in: text) { changed = true }
      shift += edit.replacement.count - edit.range.length
    }
    return changed
  }

  /// 本文 `text` の行 `lines` への差し込みを、行の中身に収める。変われば true。
  private mutating func fit(_ lines: [Int], of source: Int?, in text: TextRope) -> Bool {
    var changed = false
    for line in lines {
      guard let row = characters.inserted(into: line, of: source)?.row else { continue }
      let length = text.contentRange(ofRow: line).length
      let sourceLength = sources[row.source].text.contentRange(ofRow: row.sourceLine).length
      if characters.fit(line, of: source, length: length, sourceLength: sourceLength) {
        changed = true
      }
    }
    return changed
  }
}

/// 行 1 つへ差し込む字と、字を取る行。描いた段を使い回せるかは、これを比べて判断する——組んだ字は、差し込みと、字を取る
/// 出どころの本文で決まる。
struct LineInsertions: Equatable, Sendable {
  /// 字を取る出どころの番号（→ `PlacedInsertedCharacters.Source.id`）と、並びの出どころの添字。
  let sourceID: Int
  let source: Int
  /// 字を取る、出どころの行。
  let line: Int
  private(set) var spans: ArraySlice<InsertedCharacters.Span>

  /// 並び全体の差し込みの配列を保持しないコピー。
  var detached: LineInsertions {
    var copy = self
    copy.spans = ArraySlice(Array(spans))
    return copy
  }
}

/// 描く字の列。
extension PlacedInsertedCharacters {
  /// 行 `line` へ差し込む字（無ければ nil）。
  func insertions(into line: Int, of source: Int? = nil) -> LineInsertions? {
    guard !characters.isEmpty, let inserted = characters.inserted(into: line, of: source) else {
      return nil
    }
    let row = inserted.row
    return LineInsertions(
      sourceID: sources[row.source].id, source: row.source, line: row.sourceLine,
      spans: inserted.spans)
  }

  /// 行 `line` の、文書の列と描く位置の対応。
  func map(ofLine line: Int, of source: Int? = nil) -> ShownMap {
    guard !characters.isEmpty else { return .identity }
    return ShownMap(characters.inserted(into: line, of: source)?.spans ?? [])
  }

  /// 本文 `text` の行 `line`（行頭 `start` から次の行頭 `next` まで。最後の行なら nil）の、描く字の列の元。`marksWhitespace` が
  /// 偽なら、差し込んだ字の空白の点を求めない（点を使わない折り返しは、差し込みのある行の全部を読む）。
  func source(
    line: Int, of source: Int? = nil, start: Int, next: Int?, in text: TextRope,
    marksWhitespace: Bool = true
  ) -> LineShaper.Source {
    let content = LineShaper.source(start: start, next: next, in: text)
    guard !characters.isEmpty, let inserted = characters.inserted(into: line, of: source) else {
      return content
    }
    let origin = sources[inserted.row.source].text
    let originStart = origin.lineStart(inserted.row.sourceLine)
    var head = ContiguousArray<UInt16>()
    var whitespace: [Range<ShownOffset>] = []
    var (column, length) = (0, content.length)
    for span in inserted.spans where !span.text.isEmpty {
      length += span.text.count
      let end = min(span.columns.lowerBound, content.head.count)
      if column < end { head += content.head[column..<end] }
      column = max(column, end)
      let room = min(span.text.count, LineShaper.headLimit - head.count)
      guard room > 0 else { continue }
      let taken = span.text.lowerBound..<span.text.lowerBound + room
      if marksWhitespace {
        let shift = head.count - taken.lowerBound
        whitespace += Self.whitespace(in: taken, ofLine: inserted.row.sourceLine, of: origin).map {
          ShownOffset($0.lowerBound + shift)..<ShownOffset($0.upperBound + shift)
        }
      }
      head += origin.units(in: NSRange(location: originStart + taken.lowerBound, length: room))
    }
    head += content.head[column...]
    head.removeLast(max(0, head.count - LineShaper.headLimit))
    return LineShaper.Source(
      head: head, length: length, map: ShownMap(inserted.spans), original: content.head,
      insertedWhitespace: whitespace)
  }

  /// 本文 `text` の行 `line` の字 `columns` のうち、空白の点を出す並び（行の列。昇順）。並びが続くかは隣の 1 単位で、行末の
  /// `\r` かは後ろの 2 単位で分かるので、読むのはそこまで。
  private static func whitespace(
    in columns: Range<Int>, ofLine line: Int, of text: TextRope
  ) -> [Range<Int>] {
    let content = text.contentRange(ofRow: line)
    let from = max(0, columns.lowerBound - 1)
    let to = min(content.length, columns.upperBound + 2)
    let units = text.units(in: NSRange(location: content.location + from, length: to - from))
    return WhitespaceRuns.runs(in: units).compactMap { run in
      let part = (run.lowerBound + from..<run.upperBound + from).clamped(to: columns)
      return part.isEmpty ? nil : part
    }
  }

  /// 本文 `text` の連続する行 `lines` の折り返し（1 段に収まる行は nil。→ `LineWrap.wrap(rows:in:_:resuming:)`）。
  func wrap(
    _ lines: Range<Int>, of source: Int? = nil, in text: TextRope, _ metrics: LineWrap.Metrics,
    resuming: LineWrap.Resume? = nil
  ) -> [WrappedLine?] {
    let inserted = characters.isEmpty ? [] : characters.insertedLines(in: lines, of: source)
    guard !inserted.isEmpty else {
      return LineWrap.wrap(rows: lines, in: text, metrics, resuming: resuming)
    }
    var result: [WrappedLine?] = []
    result.reserveCapacity(lines.count)
    var next = lines.lowerBound
    for line in inserted {
      if next < line { result += LineWrap.wrap(rows: next..<line, in: text, metrics) }
      let (shown, _) = self.source(line: line, of: source, in: text, marksWhitespace: false)
      result.append(LineWrap.wrap(LineShaper.display(shown), metrics, resuming: resuming))
      next = line + 1
    }
    if next < lines.upperBound {
      result += LineWrap.wrap(rows: next..<lines.upperBound, in: text, metrics)
    }
    return result
  }

  /// 本文 `text` の行 `line` の、描く字の列の元と、行頭のオフセット。
  func source(
    line: Int, of source: Int? = nil, in text: TextRope, marksWhitespace: Bool = true
  ) -> (source: LineShaper.Source, start: Int) {
    let start = text.lineStart(line)
    let next = line + 1 < text.lineCount ? text.lineStart(line + 1) : nil
    let content = self.source(
      line: line, of: source, start: start, next: next, in: text, marksWhitespace: marksWhitespace)
    return (content, start)
  }

  /// 文書の行 `line` を列 `column` から後ろで編集しても変わらない、描く字の列の頭の長さ。編集に掛かる差し込みは 1 つにまとまって
  /// 字が増えるので、掛かりうる最初の差し込みより前まで。
  func unchanged(before column: Int, ofLine line: Int) -> ShownOffset {
    let touched = characters.inserted(into: line, of: nil)?.spans
      .first { $0.columns.upperBound >= column }
    return map(ofLine: line)
      .shown(ofColumn: min(column, touched?.columns.lowerBound ?? column), upstream: true)
  }
}

extension RowLayout {
  /// 文書の行 `line` の、文書の列と描く位置の対応。
  func map(ofLine line: Int) -> ShownMap { insertedCharacters.map(ofLine: line) }

  /// 差し込んだ行 `line` の、出どころの行の列と描く位置の対応。
  func map(ofInserted line: InsertedLine) -> ShownMap {
    line.line.map { insertedCharacters.map(ofLine: $0, of: line.source) } ?? .identity
  }

  /// 文書の本文 `text` の行 `row` の、描く字の列の元と、行頭のオフセット。
  func source(row: Int, in text: TextRope) -> (source: LineShaper.Source, start: Int) {
    insertedCharacters.source(line: row, in: text)
  }
}
