import AppKit
import OrbeEditorCore

struct Unpaired {
  private(set) var ranges: [Range<Int>] = []
  private(set) var kept: (head: Int, tail: Int)?
  private(set) var delta = 0
  var all = false

  mutating func note(_ items: Range<Int>, count: Int) {
    guard !all else { return }
    guard let kept else { return ranges.append(items) }
    self.kept = (min(kept.head, items.lowerBound), min(kept.tail, count - items.upperBound))
  }

  mutating func note(head: Int, tail: Int, before: Int, count: Int) {
    guard !all, head + tail < count || before != count else { return }
    var (head, tail) = (head, tail)
    if let kept { (head, tail) = (min(head, kept.head), min(tail, kept.tail)) }
    for range in ranges {
      head = min(head, range.lowerBound)
      tail = min(tail, before - range.upperBound)
    }
    ranges = []
    kept = (head, tail)
    delta += count - before
  }

  var first: Int? {
    all ? 0 : kept?.head ?? ranges.map(\.lowerBound).min()
  }

  fileprivate func end(count: Int) -> Int {
    kept.map { count - $0.tail } ?? ranges.map(\.upperBound).max() ?? 0
  }

  static func span(_ a: Unpaired, _ b: Unpaired, counts: (Int, Int)) -> RowLayout.PairSpan? {
    if a.all || b.all { return .all }
    if a.kept == nil, b.kept == nil {
      let ranges = (a.ranges + b.ranges).sorted { $0.lowerBound < $1.lowerBound }
      var merged: [Range<Int>] = []
      for range in ranges {
        if let last = merged.last, range.lowerBound <= last.upperBound {
          merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
        } else {
          merged.append(range)
        }
      }
      return merged.isEmpty ? nil : .items(merged)
    }
    guard let head = [a.first, b.first].compactMap({ $0 }).min() else { return nil }
    let last = max(counts.0, counts.1)
    let end =
      a.delta == b.delta ? min(last, max(a.end(count: counts.0), b.end(count: counts.1))) : last
    return head < end ? .items([head..<end]) : nil
  }
}

extension MetalTextSurface {
  var wrapBytes: Int { (currentContent?.text.utf8Length ?? 0) + insertedBytesTotal }

  func noteEdited(_ unwrapped: RowLayout.Unwrapped, linesBefore before: Int) {
    guard partner != nil, let lines = rows.wrapping?.lines.lineCount,
      let first = unwrapped.lines.first, let last = unwrapped.lines.last
    else { return }
    let count = rows.itemCount
    guard unwrapped.shiftsLines else {
      for range in unwrapped.lines {
        transaction?.unpaired.note(
          rows.itemIndex(ofLine: range.lowerBound)..<rows.itemIndex(ofLine: range.upperBound),
          count: count)
      }
      return
    }
    transaction?.unpaired.note(
      head: rows.itemIndex(ofLine: first.lowerBound),
      tail: count - rows.itemIndex(ofLine: last.upperBound), before: count - (lines - before),
      count: count)
  }

  func keptInserted(placing new: [RowInsertion], lineCount: Int, sameSources: [Bool])
    -> KeptInserted
  {
    var counts = (rows.insertedCount, 0)
    for insertion in new {
      if case .lines(let lines) = insertion.content { counts.1 += lines.count }
    }
    let items = (lineCount + counts.0, lineCount + counts.1)
    let shorter = min(counts.0, counts.1)
    let old = LaidBlocks(boundaries: rows.boundaries, contents: rows.contents)
    let placed = PlacedBlocks(insertions: new)
    var longest = (
      head: commonInserted(old, placed, step: 1, limit: shorter, sameSources: sameSources), tail: 0
    )
    let same = counts.0 == counts.1
    if same, longest.head == counts.0 {
      return KeptInserted(
        lines: .whole, itemHead: items.0, itemTail: items.0, itemsBefore: items.0, items: items.1)
    }
    let isWhole = same && holdsInsertedLines(new, sameSources: sameSources)
    guard rows.wrapping != nil, partner != nil || !isWhole else {
      return KeptInserted(
        lines: isWhole ? .whole : .ends(head: 0, tail: 0), itemHead: 0, itemTail: 0,
        itemsBefore: items.0, items: items.1)
    }
    longest.tail = commonInserted(old, placed, step: -1, limit: shorter, sameSources: sameSources)
    var head = longest.head
    if longest.head + longest.tail > shorter, let first = partner?.transaction?.unpaired.first {
      head = min(longest.head, max(shorter - longest.tail, Self.insertedCount(before: first, new)))
    }
    let tail = min(longest.tail, shorter - head)
    guard partner != nil else {
      return KeptInserted(
        lines: isWhole ? .whole : .ends(head: head, tail: tail), itemHead: 0, itemTail: 0,
        itemsBefore: items.0, items: items.1)
    }
    let above = min(
      rows.boundary(ofInserted: head) ?? lineCount, Self.boundary(of: head, new) ?? lineCount)
    let below = max(
      rows.boundary(ofInserted: counts.0 - tail - 1) ?? 0,
      Self.boundary(of: counts.1 - tail - 1, new) ?? 0)
    let itemHead = head + above
    return KeptInserted(
      lines: isWhole ? .whole : .ends(head: head, tail: tail), itemHead: itemHead,
      itemTail: max(0, min(tail + lineCount - below, min(items.0, items.1) - itemHead)),
      itemsBefore: items.0, items: items.1)
  }

  private static func boundary(of index: Int, _ insertions: [RowInsertion]) -> Int? {
    guard index >= 0 else { return nil }
    var before = 0
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      if index < before + lines.count { return insertion.line }
      before += lines.count
    }
    return nil
  }

  private static func insertedCount(before item: Int, _ insertions: [RowInsertion]) -> Int {
    var before = 0
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      if insertion.line + before >= item { return before }
      if insertion.line + before + lines.count > item { return item - insertion.line }
      before += lines.count
    }
    return before
  }

  private func holdsInsertedLines(_ insertions: [RowInsertion], sameSources: [Bool]) -> Bool {
    let contents = rows.contents
    var block = 0
    var offset = 0
    var count = 0
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      for line in lines {
        while block < contents.count {
          if case .lines(let laid) = contents[block], offset < laid.count { break }
          block += 1
          offset = 0
        }
        guard block < contents.count, case .lines(let laid) = contents[block] else {
          return false
        }
        let oldRef = laid[offset].line.map {
          RowLayout.InsertedRef(source: laid[offset].source, line: $0)
        }
        let newRef = line.line.map { RowLayout.InsertedRef(source: line.source, line: $0) }
        guard insertedMatches(oldRef, newRef, sameSources: sameSources) else { return false }
        offset += 1
        count += 1
      }
    }
    return count == rows.insertedCount
  }

  func pair(with other: MetalTextSurface, changes: (Unpaired, Unpaired)) {
    guard
      let span = Unpaired.span(
        changes.0, changes.1, counts: (rows.itemCount, other.rows.itemCount))
    else { return }
    RowLayout.pair(&rows, &other.rows, span)
  }
}

struct KeptInserted {
  enum Lines: Equatable {
    case whole
    case ends(head: Int, tail: Int)
  }

  var lines: Lines
  var itemHead: Int
  var itemTail: Int
  var itemsBefore: Int
  var items: Int
}

private protocol InsertedBlocks {
  var count: Int { get }
  func lines(at index: Int) -> (boundary: Int, lines: [InsertedLine])?
}

private struct LaidBlocks: InsertedBlocks {
  let boundaries: [Int]
  let contents: [RowLayout.Content]

  var count: Int { boundaries.count }

  func lines(at index: Int) -> (boundary: Int, lines: [InsertedLine])? {
    if case .lines(let lines) = contents[index] { return (boundaries[index], lines) }
    return nil
  }
}

private struct PlacedBlocks: InsertedBlocks {
  let insertions: [RowInsertion]

  var count: Int { insertions.count }

  func lines(at index: Int) -> (boundary: Int, lines: [InsertedLine])? {
    if case .lines(let lines) = insertions[index].content { return (insertions[index].line, lines) }
    return nil
  }
}

private struct InsertedReader<Blocks: InsertedBlocks> {
  private let blocks: Blocks
  private let step: Int
  private var index: Int
  private var lines: [InsertedLine] = []
  private(set) var boundary = 0
  private(set) var unread = 0..<0

  init(_ blocks: Blocks, step: Int) {
    (self.blocks, self.step) = (blocks, step)
    index = step > 0 ? -1 : blocks.count
  }

  mutating func load() -> Bool {
    while unread.isEmpty {
      index += step
      guard index >= 0, index < blocks.count else { return false }
      guard let found = blocks.lines(at: index) else { continue }
      (boundary, lines, unread) = (found.boundary, found.lines, found.lines.indices)
    }
    return true
  }

  func target(_ offset: Int) -> RowLayout.InsertedRef? {
    let item = lines[step > 0 ? unread.lowerBound + offset : unread.upperBound - 1 - offset]
    return item.line.map { RowLayout.InsertedRef(source: item.source, line: $0) }
  }

  mutating func advance(_ count: Int) {
    unread =
      step > 0
      ? (unread.lowerBound + count)..<unread.upperBound
      : unread.lowerBound..<(unread.upperBound - count)
  }
}

private func insertedMatches(
  _ a: RowLayout.InsertedRef?, _ b: RowLayout.InsertedRef?, sameSources: [Bool]
) -> Bool {
  guard a == b else { return false }
  guard let a else { return true }
  return a.source < sameSources.count && sameSources[a.source]
}

private func commonInserted<A: InsertedBlocks, B: InsertedBlocks>(
  _ a: A, _ b: B, step: Int, limit: Int, sameSources: [Bool]
) -> Int {
  var (x, y, count) = (InsertedReader(a, step: step), InsertedReader(b, step: step), 0)
  while count < limit, x.load(), y.load(), x.boundary == y.boundary {
    let length = min(x.unread.count, y.unread.count, limit - count)
    var same = 0
    while same < length, insertedMatches(x.target(same), y.target(same), sameSources: sameSources) {
      same += 1
    }
    count += same
    guard same == length else { break }
    x.advance(same)
    y.advance(same)
  }
  return count
}
