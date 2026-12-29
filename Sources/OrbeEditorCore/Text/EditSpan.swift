import Foundation

struct EditSpan: Equatable, Sendable {
  let start: TextPoint
  let oldEnd: TextPoint
  let newEnd: TextPoint
  let isRowwise: Bool
  let keepsStartRow: Bool
  private let startRowStays: Bool
  private let endRowMoves: Bool

  init(
    start: TextPoint, oldEnd: TextPoint, newEnd: TextPoint, keepsStartRow: Bool = false,
    head: Int = 0, tail: Int = 0
  ) {
    (self.start, self.oldEnd, self.newEnd) = (start, oldEnd, newEnd)
    isRowwise = start.column == 0 && oldEnd.column == 0 && newEnd.column == 0
    self.keepsStartRow = keepsStartRow
    let isShared = start.row == oldEnd.row || start.row == newEnd.row
    startRowStays = !isRowwise && (keepsStartRow || (head > 0 && !(isShared && tail > head)))
    endRowMoves = isRowwise || (tail > 0 && !(isShared && startRowStays))
  }

  func placement(of row: Int) -> (row: Int, columns: ColumnEdit?)? {
    let endsInStartRow = newEnd.row == start.row
    if oldEnd.row == start.row, endsInStartRow {
      return (row, ColumnEdit(old: start.column..<oldEnd.column, new: start.column..<newEnd.column))
    }
    if row == start.row, startRowStays {
      guard !keepsStartRow else { return (row, nil) }
      let end = endsInStartRow ? newEnd.column : start.column
      return (row, ColumnEdit(old: start.column..<Int.max, new: start.column..<end))
    }
    guard row == oldEnd.row, endRowMoves else { return nil }
    let head = endsInStartRow ? start.column : 0
    return (newEnd.row, ColumnEdit(old: 0..<oldEnd.column, new: head..<newEnd.column))
  }
}

struct ColumnEdit: Equatable {
  let old: Range<Int>
  let new: Range<Int>
}

extension EditSpan {
  static func applying(
    _ batch: [TextEdit], to text: TextRope
  ) -> [(edit: TextEdit, span: EditSpan)] {
    let edits = batch.map { $0.narrowed(replacing: text.units(in: $0.range)) }
    let rows = text.rows(
      ofAscending: edits.flatMap { edit in
        [edit.range.location, NSMaxRange(edit.range)].map { NSRange(location: $0, length: 0) }
      }
    ).map(\.lowerBound)
    let spans = edits.indices.map { index in
      EditSpan(edits[index], from: rows[2 * index], through: rows[2 * index + 1], in: text)
    }
    guard spans.contains(where: { $0.start.row != $0.oldEnd.row || $0.start.row != $0.newEnd.row })
    else { return zip(edits, spans).reversed() }
    return zip(edits, withPlacements(spans, edits, in: text)).reversed()
  }

  private init(_ edit: TextEdit, from first: Int, through last: Int, in text: TextRope) {
    let firstStart = text.lineStart(first)
    let lastStart = last == first ? firstStart : text.lineStart(last)
    let start = TextPoint(row: first, column: edit.range.location - firstStart)
    let breaks = edit.replacement.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    let tail = edit.replacement.count - (edit.replacement.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0)
    self.init(
      start: start,
      oldEnd: TextPoint(row: last, column: NSMaxRange(edit.range) - lastStart),
      newEnd: TextPoint(row: first + breaks, column: breaks == 0 ? start.column + tail : tail))
  }

  private static func withPlacements(
    _ spans: [EditSpan], _ edits: [TextEdit], in text: TextRope
  ) -> [EditSpan] {
    var heads: [Int] = []
    for (index, span) in spans.enumerated() {
      let isFirst = index == 0 || spans[index - 1].start.row != span.start.row
      let from = isFirst ? text.lineStart(span.start.row) : edits[index - 1].range.location
      let length = text.visibleLength(from..<edits[index].range.location)
      heads.append(isFirst ? length : heads[index - 1] + length)
    }
    var result = spans
    var tail = 0
    var current = text
    for index in spans.indices.reversed() {
      let (span, end) = (spans[index], NSMaxRange(edits[index].range))
      if index + 1 < spans.count, spans[index + 1].start.row == span.oldEnd.row {
        let (next, edit) = (spans[index + 1], edits[index + 1])
        if next.newEnd.row != next.start.row { tail = 0 }
        tail += text.visibleLength(end..<edit.range.location)
        current.replace(edit.range, with: edit.replacement)
      } else {
        tail = text.visibleLength(end..<text.lineEnd(span.oldEnd.row))
      }
      result[index] = EditSpan(
        start: span.start, oldEnd: span.oldEnd, newEnd: span.newEnd,
        keepsStartRow: current.keepsStartRow(edits[index], start: span.start, oldEnd: span.oldEnd),
        head: heads[index], tail: tail)
    }
    return result
  }
}

extension TextRope {
  fileprivate func visibleLength(_ range: Range<Int>) -> Int {
    units(in: NSRange(range)).reduce(0) {
      $1 == 0x20 || $1 == 0x09 || $1 == 0x0A || $1 == 0x0D ? $0 : $0 + 1
    }
  }

  fileprivate func keepsStartRow(_ edit: TextEdit, start: TextPoint, oldEnd: TextPoint) -> Bool {
    let replacement = edit.replacement
    if replacement.isEmpty {
      guard oldEnd.row > start.row else { return false }
      let rest = remainder(after: edit.range.location, row: start.row)
      let end = remainder(after: NSMaxRange(edit.range), row: oldEnd.row)
      return rest.length == end.length && units(in: rest) == units(in: end)
    }
    guard replacement.contains(0x0A) else { return false }
    let rest = remainder(after: edit.range.location, row: start.row)
    guard replacement.count > rest.length, replacement[rest.length] == 0x0A else { return false }
    return units(in: rest).elementsEqual(replacement.prefix(rest.length))
  }

  private func remainder(after location: Int, row: Int) -> NSRange {
    let end = row + 1 < lineCount ? lineStart(row + 1) - 1 : length
    return NSRange(location: location, length: end - location)
  }
}
