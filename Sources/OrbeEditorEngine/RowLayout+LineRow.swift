import Foundation
import OrbeEditorCore

extension RowLayout {
  func lineRow(atY y: Double, lineCount: Int) -> LineRow {
    switch item(atY: y) {
    case .line(let line, let segment):
      guard line >= 0 else { return LineRow(line: 0) }
      let last = max(0, lineCount - 1)
      guard line <= last else {
        return LineRow(line: last, segment: max(0, height(ofLine: last) - 1))
      }
      return LineRow(line: line, segment: segment)
    case .block(let block):
      guard case .lines = contents[block] else { return LineRow(line: boundaries[block]) }
      let found = inserted(atY: y, block: block)
      return insertedLineRow(in: block, line: found.line, segment: found.segment)
    case .band(let index):
      return LineRow(line: folds.starts[index])
    }
  }

  func lineRowAbove(block index: Int) -> LineRow? {
    let boundary = boundaries[index]
    for block in (blocks(above: boundary - 1)..<index).reversed() {
      guard case .lines(let run) = contents[block], !run.isEmpty else { continue }
      return insertedLineRow(in: block, line: run.count - 1, segment: 0)
    }
    return boundary > 0 ? LineRow(line: boundary - 1) : nil
  }

  private func insertedLineRow(in block: Int, line: Int, segment: Int) -> LineRow {
    let boundary = boundaries[block]
    let range = blocks(above: boundary - 1)..<blocks(above: boundary)
    let before = insertedStarts[block] - insertedStarts[range.lowerBound]
    let offset = before + line - insertedLines(in: range)
    return LineRow(line: boundary, offset: offset, segment: segment)
  }

  func lineRow(of position: RowPosition) -> LineRow {
    guard position.offset < 0 else {
      return LineRow(line: position.line, segment: position.offset)
    }
    let range = blocks(above: position.line - 1)..<blocks(above: position.line)
    let total = (prefix[range.upperBound] - prefix[range.lowerBound]) / lineHeight
    let lines = insertedLines(in: range)
    let fromTop = max(0, total + max(Double(position.offset), -total)) + Self.slack
    var (top, before) = (0.0, 0)
    for index in range {
      if case .lines(let run) = contents[index] {
        let height = height(inBlock: index, lines: run.count)
        if fromTop < top + Double(height) {
          let found = inserted(atHeight: Int(fromTop - top), block: index)
          return LineRow(
            line: position.line, offset: before + found.line - lines, segment: found.segment)
        }
        top += Double(height)
        before += run.count
      } else {
        let height = heights[index] / lineHeight
        if fromTop < top + height {
          return LineRow(line: position.line, offset: before - lines)
        }
        top += height
      }
    }
    return LineRow(line: position.line)
  }

  func position(ofLineRow row: LineRow) -> RowPosition {
    guard row.offset < 0 else {
      return RowPosition(
        line: row.line, offset: min(row.segment, max(0, height(ofLine: row.line) - 1)))
    }
    let offset = (unit(ofLineRow: row) - unit(ofLine: row.line) - Self.slack).rounded(.up)
    return RowPosition(line: row.line, offset: Int(offset))
  }

  func unit(ofLineRow row: LineRow) -> Double {
    guard row.offset < 0 else {
      return unit(ofLine: row.line)
        + Double(min(row.segment, max(0, height(ofLine: row.line) - 1)))
    }
    let range = blocks(above: row.line - 1)..<blocks(above: row.line)
    let head =
      unit(ofLine: row.line) - (prefix[range.upperBound] - prefix[range.lowerBound]) / lineHeight
    let count = insertedLines(in: range)
    let target = max(0, count + max(row.offset, -count))
    var (top, before) = (head, 0)
    for index in range {
      if case .lines(let run) = contents[index] {
        if target < before + run.count {
          let line = target - before
          let segment = min(row.segment, height(ofInserted: line, inBlock: index) - 1)
          return top + Double(insertedHeight(before: line, inBlock: index) + segment)
        }
        top += Double(height(inBlock: index, lines: run.count))
        before += run.count
      } else {
        top += heights[index] / lineHeight
      }
    }
    return unit(ofLine: row.line)
  }

  func wrap(of row: LineRow) -> WrappedLine? {
    guard row.offset < 0 else { return wrap(ofLine: row.line) }
    guard let (block, line) = inserted(of: row) else { return nil }
    return wrap(ofInserted: line, inBlock: block)
  }

  func map(of row: LineRow) -> ShownMap {
    guard row.offset < 0 else { return map(ofLine: row.line) }
    guard let (block, line) = inserted(of: row), case .lines(let lines) = contents[block] else {
      return .identity
    }
    return map(ofInserted: lines[line])
  }

  private func inserted(of row: LineRow) -> (block: Int, line: Int)? {
    let range = blocks(above: row.line - 1)..<blocks(above: row.line)
    let count = insertedLines(in: range)
    let target = max(0, count + max(row.offset, -count))
    var before = 0
    for index in range {
      guard case .lines(let run) = contents[index] else { continue }
      if target < before + run.count { return (index, target - before) }
      before += run.count
    }
    return nil
  }

  private func insertedLines(in range: Range<Int>) -> Int {
    range.reduce(0) { count, index in
      if case .lines(let run) = contents[index] { return count + run.count }
      return count
    }
  }
}
