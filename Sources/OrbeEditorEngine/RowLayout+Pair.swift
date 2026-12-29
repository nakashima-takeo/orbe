import Foundation
import OrbeEditorCore

extension RowLayout {
  var hasBlankSegments: Bool {
    wrapping.map { $0.lines.hasBlankSegments || $0.inserted.hasBlankSegments } ?? false
  }

  func blankSegments(ofLine line: Int) -> Int { wrapping?.lines.blankSegments(ofLine: line) ?? 0 }

  static func textSegment(_ offset: Int, in wrap: WrappedLine?) -> Int? {
    offset < (wrap?.segments ?? 1) ? offset : nil
  }

  var itemCount: Int { wrapping.map { $0.lines.lineCount + insertedCount } ?? 0 }

  func itemIndex(ofLine line: Int) -> Int {
    let above = blocks(above: line)
    return line + (above < count ? insertedStarts[above] : insertedCount)
  }

  func itemIndex(of row: LineRow) -> Int {
    guard row.offset < 0 else { return itemIndex(ofLine: row.line) }
    let range = blocks(above: row.line - 1)..<blocks(above: row.line)
    let first = range.isEmpty ? insertedCount : insertedStarts[range.lowerBound]
    let end = range.upperBound < count ? insertedStarts[range.upperBound] : insertedCount
    return row.line + max(first, end + max(row.offset, first - end))
  }

  func itemIndex(ofInserted index: Int) -> Int { (boundary(ofInserted: index) ?? 0) + index }

  func wrapAndMap(ofItem index: Int) -> (wrap: WrappedLine?, map: ShownMap)? {
    guard let wrapping, index >= 0, index < itemCount else { return nil }
    let at = place(ofItem: index)
    guard let block = insertedBlock(from: at), block.boundary <= at.line,
      case .lines(let lines) = contents[block.block]
    else { return (wrapping.lines.wrap(ofLine: at.line), map(ofLine: at.line)) }
    return (
      wrapping.inserted.wrap(ofLine: at.inserted),
      map(ofInserted: lines[at.inserted - insertedStarts[block.block]])
    )
  }

  enum PairSpan: Equatable {
    case items([Range<Int>])
    case all
  }

  static func pair(_ a: inout RowLayout, _ b: inout RowLayout, _ span: PairSpan) {
    guard a.wrapping != nil, b.wrapping != nil else {
      guard span == .all else { return }
      a.resetItemHeights()
      b.resetItemHeights()
      return
    }
    let ranges: [Range<Int>]
    switch span {
    case .all: ranges = [0..<max(a.itemCount, b.itemCount)]
    case .items(let items):
      let elements = max(a.elementCount, b.elementCount)
      let merged = items.count * 64 >= elements && items.count > 1
      ranges =
        merged
        ? [items[0].lowerBound..<(items.map(\.upperBound).max() ?? 0)] : items
    }
    for range in ranges where !range.isEmpty {
      let (inA, inB) = (a.items(range), b.items(range))
      var (outA, outB) = (BlankWriter(inA.stretches), BlankWriter(inB.stretches))
      var (nextA, nextB) = (inA.runs.makeIterator(), inB.runs.makeIterator())
      var (runA, runB) = (nextA.next(), nextB.next())
      while let own = runA, let other = runB {
        let count = min(own.lines, other.lines)
        let height = max(own.segments, other.segments)
        outA.write(count, height - own.segments)
        outB.write(count, height - other.segments)
        runA =
          own.lines > count
          ? LineWraps.SegmentRun(lines: own.lines - count, segments: own.segments) : nextA.next()
        runB =
          other.lines > count
          ? LineWraps.SegmentRun(lines: other.lines - count, segments: other.segments)
          : nextB.next()
      }
      let (blankA, blankB) = (outA.finish(), outB.finish())
      a.setBlankSegments(
        lines: inA.lines, blankA.lines, inserted: inA.inserted, blankA.inserted)
      b.setBlankSegments(
        lines: inB.lines, blankB.lines, inserted: inB.inserted, blankB.inserted)
    }
  }

  private var elementCount: Int {
    wrapping.map { $0.lines.elementCount + $0.inserted.elementCount } ?? 0
  }

  private struct Stretch {
    let isInserted: Bool
    let count: Int
  }

  private struct ItemRuns {
    var lines: Range<Int>
    var inserted: Range<Int>
    var stretches: [Stretch] = []
    var runs: [LineWraps.SegmentRun] = []
  }

  private struct ItemPlace {
    var line: Int
    var inserted: Int
    var block: Int
  }

  private struct InsertedBlock {
    let block: Int
    let boundary: Int
    let end: Int
  }

  private func place(ofItem index: Int) -> ItemPlace {
    let above = Self.count(boundaries.count, atOrBelow: index) {
      boundaries[$0] + insertedStarts[$0]
    }
    guard above > 0 else { return ItemPlace(line: index, inserted: 0, block: 0) }
    let last = above - 1
    var held = 0
    if case .lines(let run) = contents[last] { held = run.count }
    let local = index - (boundaries[last] + insertedStarts[last])
    let inserted = insertedStarts[last] + min(local, held)
    return ItemPlace(line: index - inserted, inserted: inserted, block: local < held ? last : above)
  }

  private func insertedBlock(from place: ItemPlace) -> InsertedBlock? {
    var block = place.block
    while block < contents.count {
      if case .lines(let run) = contents[block],
        insertedStarts[block] + run.count > place.inserted
      {
        return InsertedBlock(
          block: block, boundary: boundaries[block], end: insertedStarts[block] + run.count)
      }
      block += 1
    }
    return nil
  }

  private func items(_ range: Range<Int>) -> ItemRuns {
    guard let wrapping else { preconditionFailure("項目を読むのは、折り返している並び") }
    let lineCount = wrapping.lines.lineCount
    let end = min(range.upperBound, lineCount + insertedCount)
    var item = min(range.lowerBound, end)
    var at = place(ofItem: item)
    var result = ItemRuns(lines: at.line..<at.line, inserted: at.inserted..<at.inserted)
    var lines = LineWraps.SegmentReader(wrapping.lines, from: at.line)
    var inserted = LineWraps.SegmentReader(wrapping.inserted, from: at.inserted)
    while item < end {
      let next = insertedBlock(from: at)
      let count: Int
      if let next, next.boundary <= at.line {
        count = min(next.end - at.inserted, end - item)
        inserted.read(count, into: &result.runs)
        result.stretches.append(Stretch(isInserted: true, count: count))
        at.inserted += count
      } else {
        count = min((next?.boundary ?? lineCount) - at.line, end - item)
        lines.read(count, into: &result.runs)
        result.stretches.append(Stretch(isInserted: false, count: count))
        at.line += count
      }
      at.block = next?.block ?? contents.count
      item += count
    }
    result.lines = result.lines.lowerBound..<at.line
    result.inserted = result.inserted.lowerBound..<at.inserted
    return result
  }

  private struct BlankWriter {
    private let stretches: [Stretch]
    private var index = 0
    private var left: Int
    private var lines: [BlankRun] = []
    private var inserted: [BlankRun] = []
    private var lastLine = (count: 0, blank: 0)
    private var lastInserted = (count: 0, blank: 0)

    init(_ stretches: [Stretch]) {
      self.stretches = stretches
      left = stretches.first?.count ?? 0
    }

    mutating func write(_ count: Int, _ blank: Int) {
      var count = count
      while count > 0, index < stretches.count {
        let taken = min(count, left)
        if stretches[index].isInserted {
          Self.extend(&lastInserted, taken, blank, into: &inserted)
        } else {
          Self.extend(&lastLine, taken, blank, into: &lines)
        }
        count -= taken
        left -= taken
        if left == 0 {
          index += 1
          left = index < stretches.count ? stretches[index].count : 0
        }
      }
    }

    mutating func finish() -> (lines: [BlankRun], inserted: [BlankRun]) {
      while index < stretches.count { write(left, 0) }
      if lastLine.count > 0 { lines.append(BlankRun(lines: lastLine.count, each: lastLine.blank)) }
      if lastInserted.count > 0 {
        inserted.append(BlankRun(lines: lastInserted.count, each: lastInserted.blank))
      }
      (lastLine, lastInserted) = ((0, 0), (0, 0))
      return (lines, inserted)
    }

    private static func extend(
      _ last: inout (count: Int, blank: Int), _ count: Int, _ blank: Int,
      into runs: inout [BlankRun]
    ) {
      if last.blank == blank {
        last.count += count
      } else {
        if last.count > 0 { runs.append(BlankRun(lines: last.count, each: last.blank)) }
        last = (count, blank)
      }
    }
  }
}
