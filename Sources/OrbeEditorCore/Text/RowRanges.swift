import Foundation

/// `RowRanges` の行。`line` は、編集でずらす本文の行。
public protocol RangedRow: Equatable, Sendable {
  var line: Int { get set }
}

/// `RowRanges` の範囲。`columns` は、編集でずらす本文の行の中の範囲（UTF-16）。
public protocol ColumnSpan: Equatable, Sendable {
  var columns: Range<Int> { get set }
  /// 自分から、同じ行の後ろの範囲 `last` までを 1 つにまとめる。
  mutating func extend(through last: Self)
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

  func firstEntry(atOrAfter line: Int) -> Int { firstEntry { $0.line >= line } }

  /// `reaches` が真になる最初の行の、`entries` の添字（行の昇順に偽から真へ 1 度だけ変わる条件で引く）。
  func firstEntry(where reaches: (Row) -> Bool) -> Int {
    var (low, high) = (0, entries.count)
    while low < high {
      let middle = (low + high) / 2
      if reaches(entries[middle].row) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}

/// 編集でのずらし。
extension RowRanges {
  /// 当てた順の編集の列（どれもその直前の本文の座標）で、最初の編集の前の本文に対する範囲を、最後の編集の後の本文へ写す。
  /// 行は、編集の後に中身が続く行へ付け替え（→ `EditSpan.placement(of:)`）、置き換えた区間に掛かる・接する範囲は、置換後の
  /// 区間まで広げて 1 つにまとめる。新しい範囲は作らない。
  ///
  /// 行の列を「今の編集より前」（`front` の手前）と「掛かる・後ろ」（`back` 以降。行に `shift` を足して読む）に分けて持つ
  /// ので、後ろから当てた束の手間は、編集の数と行の数の和に比例する。変わる所が無ければ配列に書かない——描く材料と共有して
  /// いる配列は、書くと全体が写される。
  mutating func track(through edits: some Sequence<EditSpan>) {
    var (front, back) = (entries.count, entries.count)
    var shift = 0
    var hasGaps = false
    for edit in edits {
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
      if replaceTouched(by: edit, shift: shift, front: &front, back: &back) { hasGaps = true }
      shift += edit.newEnd.row - edit.oldEnd.row
    }
    if shift != 0 {
      for index in back..<entries.count { entries[index].row.line += shift }
    }
    if front < back { entries.removeSubrange(front..<back) }
    if hasGaps { pack() }
  }

  /// 編集 `edit` に掛かる行（`back` 以降の先頭）を、付き先の行へ移して `front` の後ろに置く。外した行かまとめた範囲が
  /// あれば true。
  private mutating func replaceTouched(
    by edit: EditSpan, shift: Int, front: inout Int, back: inout Int
  ) -> Bool {
    var hasGaps = false
    while back < entries.count, entries[back].row.line + shift <= edit.oldEnd.row {
      var entry = entries[back]
      if let placement = edit.placement(of: entry.row.line + shift) {
        entry.row.line = placement.row
        entry.spans = replace(placement.columns, in: entry.spans)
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

  private mutating func move(_ source: Int, to target: Int, by shift: Int) {
    var entry = entries[source]
    entry.row.line += shift
    entries[target] = entry
  }

  /// 行の中の置換 `edit` で、その行の範囲（`spans` の `indices`）をずらす。まとめて減った分は `indices` の後ろを空ける。
  private mutating func replace(_ edit: ColumnEdit, in indices: Range<Int>) -> Range<Int> {
    var first = indices.lowerBound
    while first < indices.upperBound, spans[first].columns.upperBound < edit.lower { first += 1 }
    var end = first
    while end < indices.upperBound, spans[end].columns.lowerBound <= edit.oldUpper { end += 1 }
    let change = edit.newUpper - edit.oldUpper
    var next = first
    if first < end {
      var merged = spans[first]
      merged.extend(through: spans[end - 1])
      let columns = merged.columns
      merged.columns =
        min(
          columns.lowerBound, edit.lower)..<(columns.upperBound > edit.oldUpper
        ? columns.upperBound + change : edit.newUpper)
      if spans[first] != merged { spans[first] = merged }
      next += 1
    }
    guard change != 0 || next != end else { return indices }
    for index in end..<indices.upperBound {
      var span = spans[index]
      span.columns = (span.columns.lowerBound + change)..<(span.columns.upperBound + change)
      spans[next] = span
      next += 1
    }
    return indices.lowerBound..<next
  }

  /// 外した行と、まとめた範囲の空きを詰める。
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

/// 編集 1 つの始まりと終わりの位置（前の終わりは編集の前の本文、後の終わりは編集の後の本文の位置）。
struct EditSpan: Equatable, Sendable {
  let start: TextPoint
  let oldEnd: TextPoint
  let newEnd: TextPoint

  /// 編集の束 `batch`（束の前の本文 `text` の座標で、重ならない昇順）を文書が当てるときの、編集の列の位置。文書は後ろから
  /// 1 つずつ、変わらない先頭と末尾を落とした編集（→ `TextEdit.narrowed`）にして当てる。
  static func applying(_ batch: [TextEdit], to text: TextRope) -> [EditSpan] {
    let edits = batch.map { $0.narrowed(replacing: text.units(in: $0.range)) }
    let rows = text.rows(
      ofAscending: edits.flatMap { edit in
        [edit.range.location, NSMaxRange(edit.range)].map { NSRange(location: $0, length: 0) }
      }
    ).map(\.lowerBound)
    return edits.indices.reversed().map { index in
      let edit = edits[index]
      let (first, last) = (rows[2 * index], rows[2 * index + 1])
      let firstStart = text.lineStart(first)
      let start = TextPoint(row: first, column: edit.range.location - firstStart)
      let lastStart = last == first ? firstStart : text.lineStart(last)
      let breaks = edit.replacement.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
      let tail = edit.replacement.count - (edit.replacement.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0)
      return EditSpan(
        start: start, oldEnd: TextPoint(row: last, column: NSMaxRange(edit.range) - lastStart),
        newEnd: TextPoint(row: first + breaks, column: breaks == 0 ? start.column + tail : tail))
    }
  }

  /// 編集に掛かる行 `row`（編集の前の本文の `start.row...oldEnd.row`）の残った字が付く編集の後の行と、その行の中の置換。
  /// 残った字が無い行と、前の行の残った字の後ろへつながる行は nil。
  func placement(of row: Int) -> (row: Int, columns: ColumnEdit)? {
    let endsInStartRow = newEnd.row == start.row
    if row == start.row, start.column > 0 {
      return (
        row,
        ColumnEdit(
          lower: start.column,
          oldUpper: endsInStartRow && oldEnd.row == row ? oldEnd.column : .max,
          newUpper: endsInStartRow ? newEnd.column : start.column)
      )
    }
    guard row == oldEnd.row, start.column == 0 || !endsInStartRow else { return nil }
    return (
      newEnd.row, ColumnEdit(lower: 0, oldUpper: oldEnd.column, newUpper: newEnd.column)
    )
  }
}

/// 1 行の中の置換——桁 `lower..<oldUpper` を `lower..<newUpper` にする。行の終わりまで置き換えるなら `oldUpper` は `Int.max`。
struct ColumnEdit: Equatable {
  let lower: Int
  let oldUpper: Int
  let newUpper: Int
}
