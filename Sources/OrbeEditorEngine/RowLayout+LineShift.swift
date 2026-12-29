import Foundation
import OrbeEditorCore

extension RowLayout {
  static func count(_ lines: [Int], atOrBelow line: Int) -> Int {
    count(lines.count, atOrBelow: line) { lines[$0] }
  }

  static func count(_ count: Int, atOrBelow line: Int, _ lineAt: (Int) -> Int) -> Int {
    var low = 0
    var high = count
    while low < high {
      let mid = (low + high) / 2
      if lineAt(mid) <= line { low = mid + 1 } else { high = mid }
    }
    return low
  }

  static func anchor(of boundary: Int, in text: TextRope) -> Int {
    guard boundary < text.lineCount else { return text.length }
    let newline = text.lineStart(boundary) - 1
    guard newline > 0, text.units(in: NSRange(location: newline - 1, length: 1)).first == 0x0D
    else { return newline }
    return newline - 1
  }

  struct LineChange {
    var start: Int
    var end: Int
    var rows: ClosedRange<Int>
    var delta: Int

    static func of(_ edits: [TextEdit], in before: TextRope) -> [LineChange] {
      let ends = before.rows(
        ofAscending: edits.flatMap { edit in
          [
            NSRange(location: edit.range.location, length: 0),
            NSRange(location: NSMaxRange(edit.range), length: 0),
          ]
        })
      return edits.enumerated().map { index, edit in
        let rows = ends[2 * index].lowerBound...ends[2 * index + 1].lowerBound
        return LineChange(
          start: edit.range.location, end: NSMaxRange(edit.range), rows: rows,
          delta: edit.replacement.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } - (rows.count - 1))
      }
    }
  }

  struct LineGroup {
    var rows: ClosedRange<Int>
    var start: Int
    var delta: Int

    static func of(_ changes: [LineChange]) -> [LineGroup] {
      var groups: [LineGroup] = []
      for change in changes {
        if let last = groups.last, change.rows.lowerBound <= last.rows.upperBound {
          groups[groups.count - 1].rows =
            last.rows.lowerBound...max(last.rows.upperBound, change.rows.upperBound)
          groups[groups.count - 1].delta += change.delta
        } else {
          groups.append(LineGroup(rows: change.rows, start: change.start, delta: change.delta))
        }
      }
      return groups
    }
  }

  struct LineShift {
    let changes: [LineChange]
    let before: TextRope
    let total: Int
    let firstRow: Int
    let lastRow: Int
    let keepsLineCounts: Bool

    init(changes: [LineChange], before: TextRope) {
      self.changes = changes
      self.before = before
      total = changes.reduce(0) { $0 + $1.delta }
      firstRow = changes[0].rows.lowerBound
      lastRow = changes.map(\.rows.upperBound).max() ?? 0
      keepsLineCounts = changes.allSatisfy { $0.delta == 0 }
    }

    func apply(to lines: inout [Int]) -> Bool {
      guard let range = moving(lines.count, { lines[$0] }) else { return false }
      for index in range { lines[index] = shifted(lines[index]) }
      return true
    }

    func apply(to spans: inout [LineSpan]) -> Bool {
      guard let range = moving(spans.count, { spans[$0].line }) else { return false }
      for index in range { spans[index].line = shifted(spans[index].line) }
      return true
    }

    private func moving(_ count: Int, _ lineAt: (Int) -> Int) -> Range<Int>? {
      if keepsLineCounts { return movingInside(count, lineAt) }
      let start = RowLayout.count(count, atOrBelow: firstRow, lineAt)
      var end = start
      var moves = false
      while end < count {
        let line = lineAt(end)
        if line - 1 > lastRow {
          guard total != 0 else { break }
          return start..<count
        }
        if shifted(line) != line { moves = true }
        end += 1
      }
      return moves ? start..<end : nil
    }

    private func movingInside(_ count: Int, _ lineAt: (Int) -> Int) -> Range<Int>? {
      var range: Range<Int>?
      for change in changes where change.rows.upperBound > change.rows.lowerBound {
        let from = RowLayout.count(count, atOrBelow: change.rows.lowerBound + 1, lineAt)
        let to = RowLayout.count(count, atOrBelow: change.rows.upperBound + 1, lineAt)
        for index in from..<to where shifted(lineAt(index)) != lineAt(index) {
          range = min(range?.lowerBound ?? index, index)..<(index + 1)
        }
      }
      return range
    }

    private func shifted(_ boundary: Int) -> Int {
      guard boundary - 1 <= lastRow else { return boundary + total }
      let anchor = RowLayout.anchor(of: boundary, in: before)
      var row = boundary - 1
      var delta = 0
      for change in changes {
        guard change.start < anchor else { break }
        if anchor < change.end {
          row = before.row(containing: change.start)
        } else {
          delta += change.delta
        }
      }
      return row + delta + 1
    }
  }

  struct Unwrapped {
    var lines: [Range<Int>] = []
    var resumes: [LineWrap.Resume?] = []
    var changed = false
    var shiftsLines = false
    var placements = 0
  }

  func planUnwrap(
    _ changes: [LineChange], in before: TextRope, into unwrapped: inout Unwrapped,
    _ edits: inout [(lines: Range<Int>, with: [WrappedLine?])]
  ) {
    guard let wraps = wrapping?.lines else { return }
    var shifted = 0
    for group in LineGroup.of(changes) {
      let lines = group.rows.lowerBound..<(group.rows.upperBound + 1)
      let count = lines.count + group.delta
      unwrapped.lines.append(lines.lowerBound + shifted..<lines.lowerBound + shifted + count)
      shifted += group.delta
      if group.delta != 0 { unwrapped.shiftsLines = true }
      let single = lines.count == 1 && group.delta == 0
      let old = single ? wraps.wrap(ofLine: lines.lowerBound) : nil
      unwrapped.resumes.append(
        old.map {
          LineWrap.Resume(
            old: $0,
            edited: insertedCharacters.unchanged(
              before: group.start - before.lineStart(lines.lowerBound), ofLine: lines.lowerBound))
        }
      )
      let plain =
        group.delta == 0
        && (single
          ? old == nil
          : wraps.height(before: lines.upperBound) - wraps.height(before: lines.lowerBound)
            == lines.count)
      if !plain { edits.append((lines, [WrappedLine?](repeating: nil, count: count))) }
    }
  }
}
