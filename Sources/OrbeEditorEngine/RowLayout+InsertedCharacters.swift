import Foundation
import OrbeEditorCore

struct PlacedInsertedCharacters: Sendable {
  struct Source: Sendable {
    let id: Int
    let text: TextRope
  }

  private(set) var characters = InsertedCharacters()
  private(set) var sources: [Source] = []
  private(set) var placements = 0
  private var lastSourceID = 0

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

  mutating func track(through edits: [TextEdit], in before: TextRope) -> Bool {
    !characters.document.isEmpty && characters.track(through: edits, in: before)
  }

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

struct LineInsertions: Equatable, Sendable {
  let sourceID: Int
  let source: Int
  let line: Int
  private(set) var spans: ArraySlice<InsertedCharacters.Span>

  var detached: LineInsertions {
    var copy = self
    copy.spans = ArraySlice(Array(spans))
    return copy
  }
}

extension PlacedInsertedCharacters {
  func insertions(into line: Int, of source: Int? = nil) -> LineInsertions? {
    guard !characters.isEmpty, let inserted = characters.inserted(into: line, of: source) else {
      return nil
    }
    let row = inserted.row
    return LineInsertions(
      sourceID: sources[row.source].id, source: row.source, line: row.sourceLine,
      spans: inserted.spans)
  }

  func map(ofLine line: Int, of source: Int? = nil) -> ShownMap {
    guard !characters.isEmpty else { return .identity }
    return ShownMap(characters.inserted(into: line, of: source)?.spans ?? [])
  }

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

  func source(
    line: Int, of source: Int? = nil, in text: TextRope, marksWhitespace: Bool = true
  ) -> (source: LineShaper.Source, start: Int) {
    let start = text.lineStart(line)
    let next = line + 1 < text.lineCount ? text.lineStart(line + 1) : nil
    let content = self.source(
      line: line, of: source, start: start, next: next, in: text, marksWhitespace: marksWhitespace)
    return (content, start)
  }

  func unchanged(before column: Int, ofLine line: Int) -> ShownOffset {
    let touched = characters.inserted(into: line, of: nil)?.spans
      .first { $0.columns.upperBound >= column }
    return map(ofLine: line)
      .shown(ofColumn: min(column, touched?.columns.lowerBound ?? column), upstream: true)
  }
}

extension RowLayout {
  func map(ofLine line: Int) -> ShownMap { insertedCharacters.map(ofLine: line) }

  func map(ofInserted line: InsertedLine) -> ShownMap {
    line.line.map { insertedCharacters.map(ofLine: $0, of: line.source) } ?? .identity
  }

  func source(row: Int, in text: TextRope) -> (source: LineShaper.Source, start: Int) {
    insertedCharacters.source(line: row, in: text)
  }
}
