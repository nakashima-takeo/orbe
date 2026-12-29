import Foundation

public struct InsertedCharacters: Equatable, Sendable {
  public typealias Rows = RowRanges<Row, Span>

  public struct Row: RangedRow {
    public var line: Int
    public var source: Int
    public var sourceLine: Int

    public init(line: Int, source: Int, sourceLine: Int) {
      self.line = line
      self.source = source
      self.sourceLine = sourceLine
    }
  }

  public struct Span: ColumnSpan {
    public var columns: Range<Int>
    public var text: Range<Int>
    public var style: Int

    public init(columns: Range<Int>, text: Range<Int>, style: Int) {
      self.columns = columns
      self.text = text
      self.style = style
    }

    public mutating func extend(through last: Span) {
      columns = columns.lowerBound..<last.columns.upperBound
      text = text.lowerBound..<last.text.upperBound
    }
  }

  public var document: Rows
  public var sources: [Rows]

  public init(document: Rows = Rows(), sources: [Rows] = []) {
    self.document = document
    self.sources = sources
  }
}

extension InsertedCharacters.Rows {
  public mutating func append(
    _ pairs: LinePairs, into side: LinePair.Side, in lines: Range<Int> = 0..<Int.max,
    from source: Int, movedBy offset: Int = 0, style: Int
  ) {
    let isOld = side == .old
    let line = { (pair: LinePair) in isOld ? pair.old : pair.new }
    append(
      pairs, from: { line($0) >= lines.lowerBound }, while: { line($0) < lines.upperBound },
      row: {
        InsertedCharacters.Row(
          line: line($0), source: source, sourceLine: (isOld ? $0.new : $0.old) + offset)
      },
      span: {
        InsertedCharacters.Span(
          columns: isOld ? $0.old.upperBound..<$0.old.upperBound : $0.new,
          text: isOld ? $0.new : $0.old, style: style)
      })
  }
}

extension InsertedCharacters {
  public struct Line: Equatable, Sendable {
    public let row: Row
    public let spans: ArraySlice<Span>
  }

  public var isEmpty: Bool { document.isEmpty && sources.allSatisfy(\.isEmpty) }

  public func inserted(into line: Int, of source: Int?) -> Line? {
    guard let rows = rows(of: source) else { return nil }
    let index = rows.firstEntry(atOrAfter: line)
    guard index < rows.entries.count, rows.entries[index].row.line == line else { return nil }
    return Line(row: rows.entries[index].row, spans: rows.spans[rows.entries[index].spans])
  }

  public func insertedLines(in lines: Range<Int>, of source: Int?) -> [Int] {
    guard let rows = rows(of: source) else { return [] }
    return rows.entries[rows.firstEntry(atOrAfter: lines.lowerBound)...].lazy
      .map(\.row.line).prefix { $0 < lines.upperBound }.map { $0 }
  }

  public mutating func track(through edits: [TextEdit], in text: TextRope) -> Bool {
    document.track(through: EditSpan.applying(edits, to: text).lazy.map(\.span))
  }

  public mutating func fit(
    _ line: Int, of source: Int?, length: Int, sourceLength: Int
  ) -> Bool {
    let fitted = { (span: inout Span) in
      span.columns = span.columns.clamped(to: 0..<length)
      span.text = span.text.clamped(to: 0..<sourceLength)
    }
    guard let source else { return document.updateSpans(of: line, fitted) }
    return sources[source].updateSpans(of: line, fitted)
  }

  private func rows(of source: Int?) -> Rows? {
    guard let source else { return document }
    return sources.indices.contains(source) ? sources[source] : nil
  }
}

extension InsertedCharacters {
  public struct Changes: Equatable, Sendable {
    public var document: [Int]
    public var sources: [[Int]]

    public var isEmpty: Bool { document.isEmpty && sources.allSatisfy(\.isEmpty) }
  }

  public func changes(from old: InsertedCharacters, renewed: IndexSet = []) -> Changes {
    let isStale = { (row: Row) in !renewed.isEmpty && renewed.contains(row.source) }
    return Changes(
      document: document.changedLines(from: old.document, isStale: isStale),
      sources: (0..<max(sources.count, old.sources.count)).map { index in
        let isRenewed = renewed.contains(index)
        return (rows(of: index) ?? Rows()).changedLines(from: old.rows(of: index) ?? Rows()) {
          isRenewed || isStale($0)
        }
      })
  }
}
