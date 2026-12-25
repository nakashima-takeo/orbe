import Foundation

public protocol RangedRow: Equatable, Sendable {
  var line: Int { get set }
}

public protocol ColumnSpan: Equatable, Sendable {
  var columns: Range<Int> { get set }
  mutating func extend(through last: Self)
}

public struct RowRanges<Row: RangedRow, Span: ColumnSpan>: Equatable, Sendable {
  public struct Entry: Equatable, Sendable {
    public var row: Row
    public var spans: Range<Int>
  }

  public private(set) var entries: [Entry] = []
  public private(set) var spans: [Span] = []

  public init() {}

  public var isEmpty: Bool { entries.isEmpty }

  public mutating func append(_ row: Row, _ added: some Sequence<Span>) {
    let start = spans.count
    spans.append(contentsOf: added)
    entries.append(Entry(row: row, spans: start..<spans.count))
  }

  mutating func append<OtherRow, OtherSpan>(
    _ other: RowRanges<OtherRow, OtherSpan>, from reaches: (OtherRow) -> Bool,
    while isTaken: (OtherRow) -> Bool, row: @escaping (OtherRow) -> Row,
    span: @escaping (OtherSpan) -> Span
  ) {
    let taken = other.entries[other.firstEntry(where: reaches)...].prefix { isTaken($0.row) }
    guard let first = taken.first, let last = taken.last else { return }
    let source = first.spans.lowerBound..<last.spans.upperBound
    let shift = spans.count - source.lowerBound
    entries.append(
      contentsOf: taken.lazy.map {
        Entry(
          row: row($0.row),
          spans: ($0.spans.lowerBound + shift)..<($0.spans.upperBound + shift))
      })
    spans.append(contentsOf: other.spans[source].lazy.map(span))
  }

  public func spans(of line: Int) -> ArraySlice<Span> {
    let index = firstEntry(atOrAfter: line)
    guard index < entries.count, entries[index].row.line == line else { return [] }
    return spans[entries[index].spans]
  }

  func firstEntry(atOrAfter line: Int) -> Int { firstEntry { $0.line >= line } }

  func firstEntry(where reaches: (Row) -> Bool) -> Int {
    var (low, high) = (0, entries.count)
    while low < high {
      let middle = (low + high) / 2
      if reaches(entries[middle].row) { high = middle } else { low = middle + 1 }
    }
    return low
  }

  mutating func updateSpans(of line: Int, _ update: (inout Span) -> Void) -> Bool {
    let index = firstEntry(atOrAfter: line)
    guard index < entries.count, entries[index].row.line == line else { return false }
    var changed = false
    for index in entries[index].spans {
      var span = spans[index]
      update(&span)
      guard span != spans[index] else { continue }
      spans[index] = span
      changed = true
    }
    return changed
  }

  func changedLines(from old: RowRanges, isStale: (Row) -> Bool) -> [Int] {
    var changed: [Int] = []
    var before = old.entries.startIndex
    for entry in entries {
      while before < old.entries.count, old.entries[before].row.line < entry.row.line {
        changed.append(old.entries[before].row.line)
        before += 1
      }
      let isKept =
        before < old.entries.count && old.entries[before].row == entry.row
        && old.spans[old.entries[before].spans] == spans[entry.spans] && !isStale(entry.row)
      if !isKept { changed.append(entry.row.line) }
      if before < old.entries.count, old.entries[before].row.line == entry.row.line { before += 1 }
    }
    return changed + old.entries[before...].map(\.row.line)
  }
}

extension RowRanges {
  @discardableResult
  mutating func track(
    through edits: some Sequence<EditSpan>, adding added: [(edit: Int, row: Row)] = []
  ) -> Bool {
    var (front, back) = (entries.count, entries.count)
    var shift = 0
    var (changed, hasGaps) = (false, false)
    if !added.isEmpty {
      entries.append(contentsOf: added.map { Entry(row: $0.row, spans: 0..<0) })
      back = entries.count
      hasGaps = true
    }
    var added = added[...]
    for (index, edit) in edits.enumerated() {
      if front == back, shift == 0 {
        front = firstEntry(atOrAfter: edit.start.row)
        back = front
      }
      while back < entries.count, entries[back].row.line + shift < edit.start.row {
        move(back, to: front, by: shift)
        (front, back) = (front + 1, back + 1)
      }
      while front > 0, entries[front - 1].row.line >= edit.start.row {
        (front, back) = (front - 1, back - 1)
        move(front, to: back, by: -shift)
      }
      let rows = added.prefix { $0.edit == index }.map(\.row)
      added.removeFirst(rows.count)
      insert(rows, before: &back, shift: shift)
      if replaceTouched(by: edit, shift: shift, front: &front, back: &back, changed: &changed) {
        hasGaps = true
      }
      let change = edit.newEnd.row - edit.oldEnd.row
      shift += change
      changed = changed || (change != 0 && back < entries.count)
    }
    if shift != 0 {
      for index in back..<entries.count { entries[index].row.line += shift }
    }
    if front < back { entries.removeSubrange(front..<back) }
    if hasGaps { pack() }
    return changed || hasGaps
  }

  private mutating func replaceTouched(
    by edit: EditSpan, shift: Int, front: inout Int, back: inout Int, changed: inout Bool
  ) -> Bool {
    var hasGaps = false
    while back < entries.count, entries[back].row.line + shift <= edit.oldEnd.row {
      var entry = entries[back]
      let line = entry.row.line + shift
      if let placement = edit.placement(of: line) {
        changed = changed || placement.row != line
        entry.row.line = placement.row
        if let columns = placement.columns {
          entry.spans = replace(columns, in: entry.spans, changed: &changed)
        }
        hasGaps = hasGaps || entry.spans != entries[back].spans
        if entries[front] != entry { entries[front] = entry }
        front += 1
      } else {
        hasGaps = true
      }
      back += 1
    }
    return hasGaps
  }

  private mutating func insert(_ rows: [Row], before back: inout Int, shift: Int) {
    var (source, target) = (back, back - rows.count)
    back = target
    for row in rows {
      while source < entries.count, entries[source].row.line + shift < row.line {
        entries[target] = entries[source]
        (source, target) = (source + 1, target + 1)
      }
      entries[target] = Entry(row: row, spans: 0..<0)
      entries[target].row.line -= shift
      target += 1
    }
  }

  private mutating func move(_ source: Int, to target: Int, by shift: Int) {
    var entry = entries[source]
    entry.row.line += shift
    entries[target] = entry
  }

  private mutating func replace(
    _ edit: ColumnEdit, in indices: Range<Int>, changed: inout Bool
  ) -> Range<Int> {
    var first = indices.lowerBound
    while first < indices.upperBound, spans[first].columns.upperBound < edit.old.lowerBound {
      first += 1
    }
    var end = first
    while end < indices.upperBound, spans[end].columns.lowerBound <= edit.old.upperBound {
      end += 1
    }
    let change = edit.new.upperBound - edit.old.upperBound
    var next = first
    if first < end {
      var merged = spans[first]
      merged.extend(through: spans[end - 1])
      let columns = merged.columns
      let startsBefore = columns.lowerBound < edit.old.lowerBound
      let endsAfter = columns.upperBound > edit.old.upperBound
      let lower = startsBefore ? columns.lowerBound : edit.new.lowerBound
      merged.columns = lower..<(endsAfter ? columns.upperBound + change : edit.new.upperBound)
      if spans[first] != merged {
        spans[first] = merged
        changed = true
      }
      next += 1
    }
    guard change != 0 || next != end else { return indices }
    changed = changed || end < indices.upperBound
    for index in end..<indices.upperBound {
      var span = spans[index]
      span.columns = (span.columns.lowerBound + change)..<(span.columns.upperBound + change)
      spans[next] = span
      next += 1
    }
    return indices.lowerBound..<next
  }

  private mutating func pack() {
    var packed: [Span] = []
    packed.reserveCapacity(spans.count)
    for index in entries.indices {
      let start = packed.count
      packed.append(contentsOf: spans[entries[index].spans])
      entries[index].spans = start..<packed.count
    }
    spans = packed
  }
}
