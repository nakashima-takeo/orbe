import Foundation
import OrbeEditorCore

extension RowLayout {
  enum Item: Equatable {
    case line(Int, segment: Int)
    case block(Int)
    case band(Int)
  }

  func segment(ofColumn column: Int, line: Int, upstream: Bool = false) -> Int {
    wrap(ofLine: line)?.segment(
      at: map(ofLine: line).shown(ofColumn: column, upstream: upstream), upstream: upstream) ?? 0
  }

  func columns(ofSegment segment: Int, line: Int) -> (head: Int, tail: Int?) {
    let range = SegmentRange(segment, of: wrap(ofLine: line))
    let map = map(ofLine: line)
    return (map.column(at: range.start), range.end.map(map.column))
  }

  func stop(
    from place: (row: Int, segment: Int), toward step: Int, skipsFolds: Bool, in text: TextRope
  ) -> (row: Int, segment: Int) {
    var ((row, segment), step) = (place, step)
    while (0..<text.lineCount).contains(row) {
      let line = skipsFolds ? landing(row, toward: step, lineCount: text.lineCount) : row
      if line != row {
        step = line - row
        (row, segment) = (line, step > 0 ? 0 : segments(ofLine: line) - 1)
      }
      if let found = stop(inLine: row, from: segment, toward: step, in: text) {
        return (row, found)
      }
      row += step.signum()
      segment = step > 0 || row < 0 ? 0 : segments(ofLine: row) - 1
    }
    return (row, segment)
  }

  private func stop(
    inLine line: Int, from segment: Int, toward step: Int, in text: TextRope
  ) -> Int? {
    guard let wrap = wrap(ofLine: line), !map(ofLine: line).insertions.isEmpty else {
      return segment
    }
    let length = text.contentRange(ofRow: line).length
    guard length > 0 else {
      return step > 0 || segment == wrap.segments - 1 ? wrap.segments - 1 : nil
    }
    let (head, tail) = columns(ofSegment: segment, line: line)
    guard head == tail ?? length else { return segment }
    let column = step > 0 ? head : head - 1
    return (0..<length).contains(column) ? self.segment(ofColumn: column, line: line) : nil
  }

  func unit(endOfLine line: Int) -> Double { unit(ofLine: line) + Double(segments(ofLine: line)) }

  func item(atY y: Double, scale: Double = 1) -> Item {
    let y = y + lineHeight * scale * Self.slack
    var low = 0
    var high = boundaries.count
    while low < high {
      let mid = (low + high) / 2
      if top(ofBlock: mid, scale: scale) <= y { low = mid + 1 } else { high = mid }
    }
    if low > 0, y < top(ofBlock: low - 1, scale: scale) + heights[low - 1] * scale {
      return .block(low - 1)
    }
    let band = self.band(atY: y, scale: scale)
    if let index = band.band { return .band(index) }
    let unit = Int(
      ((y - (prefix[low] + band.above) * scale) / (lineHeight * scale)).rounded(.down))
    let found = line(atHeight: unit)
    return .line(found.line, segment: found.offset)
  }

  func line(atY y: Double, scale: Double = 1) -> Int { line(at: item(atY: y, scale: scale)) }

  func line(at item: Item) -> Int {
    if case .line(let line, _) = item { return line }
    return line(below: item) ?? 0
  }

  func line(below item: Item) -> Int? {
    switch item {
    case .line: nil
    case .block(let index): boundaries[index]
    case .band(let index): folds.starts[index]
    }
  }

  func lines(from: Double, to: Double, lineCount: Int, scale: Double = 1) -> ClosedRange<Int>? {
    lines(from: item(atY: from, scale: scale), to: to, lineCount: lineCount, scale: scale)
  }

  func lines(from first: Item, to: Double, lineCount: Int, scale: Double = 1) -> ClosedRange<Int>? {
    let first = max(0, line(at: first))
    let last: Int
    switch item(atY: to, scale: scale) {
    case .line(let line, _): last = min(lineCount - 1, line)
    case .block(let index): last = min(lineCount - 1, boundaries[index] - 1)
    case .band(let index): last = min(lineCount - 1, folds.starts[index] - 1)
    }
    return first <= last ? first...last : nil
  }

  func blocks(from: Double, to: Double, scale: Double = 1) -> Range<Int> {
    var low = 0
    var high = boundaries.count
    while low < high {
      let mid = (low + high) / 2
      if top(ofBlock: mid, scale: scale) + heights[mid] * scale <= from {
        low = mid + 1
      } else {
        high = mid
      }
    }
    var end = low
    while end < boundaries.count, top(ofBlock: end, scale: scale) < to { end += 1 }
    return low..<end
  }

  func position(atY y: Double, lineCount: Int) -> RowPosition {
    position(of: item(atY: y), atY: y, lineCount: lineCount)
  }

  func position(of item: Item, atY y: Double, lineCount: Int) -> RowPosition {
    switch item {
    case .line(let line, let segment):
      guard line >= 0 else { return RowPosition(line: 0) }
      let last = max(0, lineCount - 1)
      guard line <= last else {
        return RowPosition(line: last, offset: max(0, height(ofLine: last) - 1))
      }
      return RowPosition(line: line, offset: segment)
    case .block(let index):
      let line = boundaries[index]
      let offset = (y / lineHeight + Self.slack - unit(ofLine: line)).rounded(.down)
      return RowPosition(line: line, offset: Int(offset))
    case .band(let index):
      return RowPosition(line: folds.starts[index])
    }
  }

  func unit(of position: RowPosition, lineCount: Int) -> Double {
    let line = min(max(0, position.line), lineCount)
    let top = unit(ofLine: line)
    guard position.offset < 0 else {
      let height = line < lineCount ? height(ofLine: line) : 1
      return top + Double(min(position.offset, max(0, height - 1)))
    }
    let inserted = (prefix[blocks(above: line)] - prefix[blocks(above: line - 1)]) / lineHeight
    return top + max(Double(position.offset), -inserted)
  }

  func reading(of position: RowPosition, in text: TextRope) -> ReadingPosition {
    guard position.line < text.lineCount else {
      return ReadingPosition(offset: text.length + 1, rows: min(0, position.offset))
    }
    let head = text.lineStart(position.line)
    guard position.offset >= 0 else {
      return ReadingPosition(offset: head, rows: position.offset)
    }
    let offset = min(position.offset, max(0, height(ofLine: position.line) - 1))
    let segment = clampedTextSegment(offset, line: position.line)
    return ReadingPosition(
      offset: head + columns(ofSegment: segment, line: position.line).head, rows: offset - segment)
  }

  func position(ofReading reading: ReadingPosition, in text: TextRope) -> RowPosition {
    guard reading.offset <= text.length else {
      return RowPosition(line: text.lineCount, offset: min(0, reading.rows))
    }
    let point = text.point(at: reading.offset)
    guard reading.rows >= 0 else { return RowPosition(line: point.row, offset: reading.rows) }
    return RowPosition(
      line: point.row, offset: segment(ofColumn: point.column, line: point.row) + reading.rows)
  }

  func firstUnit(atY position: Double, lineCount: Int) -> Double {
    switch item(atY: position) {
    case .line(let raw, let rawSegment):
      let line = min(raw, max(0, lineCount - 1))
      let segment = line < raw ? max(0, height(ofLine: line) - 1) : rawSegment
      let top = y(ofSegment: segment, line: line)
      return unit(ofLine: line) + Double(segment)
        + min(max((position - top) / lineHeight, 0), 1)
    case .block(let index):
      return unit(ofBlock: index) + (position - top(ofBlock: index)) / lineHeight
    case .band(let index):
      return unit(ofBand: index) + (position - top(ofBand: index)) / lineHeight
    }
  }
}
