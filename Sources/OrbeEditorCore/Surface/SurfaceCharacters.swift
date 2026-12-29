import AppKit

public struct CharacterStyle: Equatable {
  public var background: NSColor
  public var roleColors: [SyntaxRole: NSColor]
  public var strikethrough: NSColor?

  public init(
    background: NSColor, roleColors: [SyntaxRole: NSColor] = [:], strikethrough: NSColor? = nil
  ) {
    self.background = background
    self.roleColors = roleColors
    self.strikethrough = strikethrough
  }
}

public struct SurfaceCharacters: Equatable, Sendable {
  public typealias Rows = RowRanges<Row, Span>

  public struct Row: RangedRow {
    public var line: Int

    public init(line: Int) {
      self.line = line
    }
  }

  public struct Span: ColumnSpan {
    public var columns: Range<Int>
    public var style: Int

    public init(columns: Range<Int>, style: Int) {
      self.columns = columns
      self.style = style
    }

    public mutating func extend(through last: Span) {
      columns = columns.lowerBound..<last.columns.upperBound
    }
  }

  public var document: Rows
  public var sources: [Rows]

  public init(document: Rows = Rows(), sources: [Rows] = []) {
    self.document = document
    self.sources = sources
  }
}

extension SurfaceCharacters.Rows {
  public mutating func append(
    _ pairs: LinePairs, _ side: LinePair.Side, in lines: Range<Int> = 0..<Int.max,
    movedBy offset: Int = 0, style: Int
  ) {
    let isOld = side == .old
    let line = { (pair: LinePair) in isOld ? pair.old : pair.new }
    append(
      pairs, from: { line($0) >= lines.lowerBound }, while: { line($0) < lines.upperBound },
      row: { SurfaceCharacters.Row(line: line($0) + offset) },
      span: { SurfaceCharacters.Span(columns: isOld ? $0.old : $0.new, style: style) })
  }
}

extension SurfaceCharacters {
  public func spans(ofLine line: Int) -> ArraySlice<Span> { document.spans(of: line) }

  public func spans(ofSource source: Int, line: Int) -> ArraySlice<Span> {
    sources.indices.contains(source) ? sources[source].spans(of: line) : []
  }

  public mutating func track(through edits: [TextEdit], in text: TextRope) {
    document.track(through: EditSpan.applying(edits, to: text).lazy.map(\.span))
  }
}
