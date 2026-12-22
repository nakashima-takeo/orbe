/// `RowRanges` の行。`line` は、編集でずらす本文の行。
public protocol RangedRow: Equatable, Sendable {
  var line: Int { get set }
}

/// `RowRanges` の範囲。`columns` は、編集でずらす本文の行の中の範囲（UTF-16）。
public protocol ColumnSpan: Equatable, Sendable {
  var columns: Range<Int> { get set }
}

/// 行の中の範囲の列——行の昇順に、行ごとの範囲（昇順で交わらない）を持つ。範囲を持たない行と、長さ 0 の範囲も残す
/// （そこで打った字に範囲を広げるため）。
public struct RowRanges<Row: RangedRow, Span: ColumnSpan>: Equatable, Sendable {
  public struct Entry: Equatable, Sendable {
    public var row: Row
    /// この行の範囲の、`spans` の添字。
    public var spans: Range<Int>
  }

  public private(set) var entries: [Entry] = []
  public private(set) var spans: [Span] = []

  public init() {}

  public var isEmpty: Bool { entries.isEmpty }

  /// 最後の行の後ろに足す。
  public mutating func append(_ row: Row, _ added: some Sequence<Span>) {
    let start = spans.count
    spans.append(contentsOf: added)
    entries.append(Entry(row: row, spans: start..<spans.count))
  }

  /// 行 `line` の範囲（行が無ければ空）。
  public func spans(of line: Int) -> ArraySlice<Span> {
    let index = firstEntry(atOrAfter: line)
    guard index < entries.count, entries[index].row.line == line else { return [] }
    return spans[entries[index].spans]
  }

  func firstEntry(atOrAfter line: Int) -> Int {
    var (low, high) = (0, entries.count)
    while low < high {
      let middle = (low + high) / 2
      if entries[middle].row.line < line { low = middle + 1 } else { high = middle }
    }
    return low
  }
}
