import Foundation

public struct TextPoint: Equatable, Sendable {
  public let row: Int
  public let column: Int

  public init(row: Int, column: Int) {
    self.row = row
    self.column = column
  }
}

public struct EditedRows: Equatable, Sendable {
  public let start: Int
  public let oldEnd: Int
  public let newEnd: Int

  init(_ span: EditSpan) {
    guard !span.isRowwise else {
      (start, oldEnd, newEnd) = (span.start.row, span.oldEnd.row, span.newEnd.row)
      return
    }
    start = span.keepsStartRow ? span.start.row + 1 : span.start.row
    oldEnd = span.oldEnd.row + 1
    newEnd = span.newEnd.row + 1
  }
}

public struct VersionedEdit: Sendable {
  public let version: Int
  public let edit: TextEdit
  let span: EditSpan

  public var start: TextPoint { span.start }
  public var oldEnd: TextPoint { span.oldEnd }
  public var newEnd: TextPoint { span.newEnd }
  public var rows: EditedRows { EditedRows(span) }

  var shiftsLines: Bool { rows.newEnd != rows.oldEnd }

  static func track(
    _ hunks: [LineHunk], through edits: some Sequence<Self>
  ) -> (hunks: [LineHunk], entered: [(edit: Int, row: LinePair)]) {
    var front = hunks
    var entered: [(edit: Int, row: LinePair)] = []
    var back: [LineHunk] = []
    var shift = 0
    for (index, edit) in edits.enumerated() {
      guard edit.shiftsLines else { continue }
      let rows = edit.rows
      let delta = rows.newEnd - rows.oldEnd
      while let top = back.last, top.newLines.upperBound + shift < rows.start {
        front.append(top.shifted(by: shift))
        back.removeLast()
      }
      while let last = front.last, last.newLines.upperBound >= rows.start {
        back.append(last.shifted(by: -shift))
        front.removeLast()
      }
      let offset = front.last.map { $0.oldLines.upperBound - $0.newLines.upperBound } ?? 0
      let (start, end) = (edit.start.row, edit.oldEnd.row)
      for row in start == end ? [start] : [start, end] where rows.start..<rows.oldEnd ~= row {
        let following = back.reversed().lazy.map { $0.shifted(by: shift) }
        guard let old = oldLine(of: row, offset: offset, following) else { continue }
        entered.append((index, LinePair(old: old, new: row)))
      }
      var new = rows.start..<rows.oldEnd
      var old = (rows.start + offset)..<(rows.oldEnd + offset)
      if let top = back.last, top.newLines.lowerBound + shift <= rows.oldEnd {
        let first = top.shifted(by: shift)
        var last = first
        while let top = back.last, top.newLines.lowerBound + shift <= rows.oldEnd {
          last = top.shifted(by: shift)
          back.removeLast()
        }
        let lower = first.newLines.lowerBound <= rows.start
        let upper = last.newLines.upperBound >= rows.oldEnd
        let after = last.oldLines.upperBound - last.newLines.upperBound
        let newStart = lower ? first.newLines.lowerBound : rows.start
        let oldStart = lower ? first.oldLines.lowerBound : old.lowerBound
        new = newStart..<(upper ? last.newLines.upperBound : rows.oldEnd)
        old = oldStart..<(upper ? last.oldLines.upperBound : rows.oldEnd + after)
      }
      shift += delta
      let edited = new.lowerBound..<(new.upperBound + delta)
      if !old.isEmpty || !edited.isEmpty {
        back.append(LineHunk(old: old, new: edited).shifted(by: -shift))
      }
    }
    return (front + back.reversed().map { $0.shifted(by: shift) }, entered)
  }

  private static func oldLine(
    of row: Int, offset: Int, _ hunks: some Sequence<LineHunk>
  ) -> Int? {
    var offset = offset
    for hunk in hunks {
      guard hunk.newLines.lowerBound <= row else { break }
      if hunk.newLines.contains(row) { return nil }
      offset = hunk.oldLines.upperBound - hunk.newLines.upperBound
    }
    return row + offset
  }
}

extension LineHunk {
  fileprivate func shifted(by delta: Int) -> LineHunk {
    LineHunk(oldStart: oldStart, oldCount: oldCount, newStart: newStart + delta, newCount: newCount)
  }
}

struct EditLog: Sendable {
  private(set) var version = 0
  private var edits: [VersionedEdit] = []

  mutating func append(_ edit: TextEdit, at span: EditSpan) -> VersionedEdit {
    version += 1
    let record = VersionedEdit(version: version, edit: edit, span: span)
    edits.append(record)
    return record
  }

  func edits(since version: Int) -> ArraySlice<VersionedEdit>? {
    let oldest = self.version - edits.count
    guard version >= oldest, version <= self.version else { return nil }
    return edits[(version - oldest)...]
  }

  mutating func discard(through version: Int) {
    let oldest = self.version - edits.count
    let count = min(max(0, version - oldest), edits.count)
    edits.removeFirst(count)
  }
}
