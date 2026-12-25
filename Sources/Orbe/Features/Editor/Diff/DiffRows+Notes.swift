import Foundation
import OrbeEditorCore

extension DiffRows {
  enum Version: Hashable {
    case old
    case new
  }

  struct Notes {
    var zones: [Zone] = []
    var commentable = CommentHunks()
    var overrides: [Override] = []
  }

  struct Override {
    let range: DiffLineRange
    let kind: OverrideKind
  }

  enum OverrideKind {
    case thread
    case draft

    var style: Int { self == .thread ? DiffStyle.threadOverride : DiffStyle.draftOverride }
  }

  struct CommentHunk: Equatable {
    let old: Range<Int>
    let new: Range<Int>
  }

  struct CommentHunks: Equatable {
    var items: [CommentHunk] = []

    func index(of line: Int, _ version: Version) -> Int? {
      let side = { (hunk: CommentHunk) in version == .old ? hunk.old : hunk.new }
      var (low, high) = (0, items.count)
      while low < high {
        let mid = (low + high) / 2
        if side(items[mid]).upperBound <= line {
          low = mid + 1
        } else {
          high = mid
        }
      }
      return low < items.count && side(items[low]).contains(line) ? low : nil
    }

    func holds(_ range: DiffLineRange) -> Bool {
      guard let found = index(of: range.end.line, range.end.version) else { return false }
      return index(of: range.first.line, range.first.version) == found
    }

    func ranges(_ version: Version) -> [(range: Range<Int>, index: Int)] {
      items.enumerated().compactMap { index, hunk in
        let range = version == .old ? hunk.old : hunk.new
        return range.isEmpty ? nil : (range, index)
      }
    }
  }

  struct Zone {
    let version: Version
    let line: Int
    let zone: any SurfaceZone
  }

  struct Slot: Hashable {
    let boundary: Int
    let depth: Int
  }

  enum Row {
    case changed(LineHunk, Int)
    case context(Int)
  }

  static func row(ofOld line: Int, _ hunks: [LineHunk]) -> Row {
    row(of: line, hunks, \.oldLines, \.newLines)
  }

  private static func row(ofNew line: Int, _ hunks: [LineHunk]) -> Row {
    row(of: line, hunks, \.newLines, \.oldLines)
  }

  private static func row(
    of line: Int, _ hunks: [LineHunk], _ own: KeyPath<LineHunk, Range<Int>>,
    _ other: KeyPath<LineHunk, Range<Int>>
  ) -> Row {
    var (low, high) = (0, hunks.count)
    while low < high {
      let mid = (low + high) / 2
      if hunks[mid][keyPath: own].lowerBound <= line { low = mid + 1 } else { high = mid }
    }
    guard low > 0 else { return .context(line) }
    let hunk = hunks[low - 1]
    let lines = hunk[keyPath: own]
    if line < lines.upperBound { return .changed(hunk, line - lines.lowerBound) }
    return .context(line + hunk[keyPath: other].upperBound - lines.upperBound)
  }

  static func sideSlots(_ zone: Zone, _ hunks: [LineHunk], old: Side, new: Side) -> (
    own: Slot, other: Slot
  )? {
    let own = Slot(boundary: zone.line + 1, depth: 0)
    switch zone.version {
    case .old:
      guard zone.line < old.lines else { return nil }
      switch row(ofOld: zone.line, hunks) {
      case .changed(let hunk, let k):
        return (own, slot(afterRow: k, of: hunk.newLines))
      case .context(let line):
        return line < new.lines ? (own, Slot(boundary: line + 1, depth: 0)) : nil
      }
    case .new:
      guard zone.line < new.lines else { return nil }
      switch row(ofNew: zone.line, hunks) {
      case .changed(let hunk, let k):
        return (own, slot(afterRow: k, of: hunk.oldLines))
      case .context(let line):
        return line < old.lines ? (own, Slot(boundary: line + 1, depth: 0)) : nil
      }
    }
  }

  private static func slot(afterRow k: Int, of lines: Range<Int>) -> Slot {
    k < lines.count
      ? Slot(boundary: lines.lowerBound + k + 1, depth: 0)
      : Slot(boundary: lines.upperBound, depth: k - lines.count + 1)
  }

  struct Slots {
    private var items: [Int: [(depth: Int, content: RowInsertion.Content)]] = [:]

    mutating func add(_ content: RowInsertion.Content, at slot: Slot) {
      items[slot.boundary, default: []].append((slot.depth, content))
    }

    func insertions(into rows: [RowInsertion]) -> [RowInsertion] {
      var result: [RowInsertion] = []
      var rest = rows[...]
      for (boundary, placed) in items.sorted(by: { $0.key < $1.key }) {
        let above = rest.prefix { $0.line < boundary }
        result += above
        rest = rest.dropFirst(above.count)
        var run: [InsertedLine] = []
        if let next = rest.first, next.line == boundary, case .lines(let lines) = next.content {
          run = lines
          rest = rest.dropFirst()
        }
        var cursor = 0
        let ordered = placed.enumerated().sorted {
          ($0.element.depth, $0.offset) < ($1.element.depth, $1.offset)
        }
        for (_, item) in ordered {
          let depth = min(item.depth, run.count)
          if depth > cursor {
            result.append(RowInsertion(line: boundary, content: .lines(Array(run[cursor..<depth]))))
            cursor = depth
          }
          result.append(RowInsertion(line: boundary, content: item.content))
        }
        if cursor < run.count {
          result.append(RowInsertion(line: boundary, content: .lines(Array(run[cursor...]))))
        }
      }
      return result + rest
    }
  }

  static func coveredLines(of range: DiffLineRange, _ lines: LineCorrespondence) -> (
    old: Range<Int>, new: Range<Int>
  ) {
    let first = range.first
    guard first.version == range.end.version else { return inlineLines(of: range, lines) }
    let lines = min(first.line, range.end.line)..<(max(first.line, range.end.line) + 1)
    return first.version == .old ? (lines, 0..<0) : (0..<0, lines)
  }

  static func commentRange(_ range: DiffLineRange, _ lines: LineCorrespondence) -> DiffLineRange {
    guard range.first.version == .new, range.end.version == .old,
      case .changed(let hunk, _) = row(ofOld: range.end.line, lines.hunks),
      hunk.newLines.contains(range.first.line)
    else { return range }
    let first = coveredLines(of: range, lines).old.lowerBound
    return DiffLineRange(start: DiffLine(version: .old, line: first), end: range.end)
  }

  static func inlineLines(of range: DiffLineRange, _ lines: LineCorrespondence) -> (
    old: Range<Int>, new: Range<Int>
  ) {
    let hunks = lines.remainders
    let ends = [order(of: range.first, hunks), order(of: range.end, hunks)].sorted()
    let (from, to) = (ends[0], ends[1])
    let new = from.line..<max(from.line, to.kind == 1 ? to.line + 1 : to.line)
    let shift = hunks.last.map { $0.newLines.upperBound - $0.oldLines.upperBound } ?? 0
    let bound = max(0, hunks.last?.oldLines.upperBound ?? 0, to.line - shift + 1)
    let old = { (line: Int) in order(of: DiffLine(version: .old, line: line), hunks) }
    let firstOld = searchOld(bound) { old($0) >= from }
    let pastOld = searchOld(bound) { old($0) > to }
    return (firstOld..<max(firstOld, pastOld), new)
  }

  private struct InlineOrder: Comparable {
    let line: Int
    let kind: Int
    let row: Int

    static func < (a: InlineOrder, b: InlineOrder) -> Bool {
      (a.line, a.kind, a.row) < (b.line, b.kind, b.row)
    }
  }

  private static func order(of line: DiffLine, _ hunks: [LineHunk]) -> InlineOrder {
    guard line.version == .old else { return InlineOrder(line: line.line, kind: 1, row: 0) }
    switch row(ofOld: line.line, hunks) {
    case .changed(let hunk, let k):
      return InlineOrder(line: hunk.newLines.lowerBound, kind: 0, row: k)
    case .context(let new): return InlineOrder(line: new, kind: 1, row: 0)
    }
  }

  private static func searchOld(_ count: Int, _ isPast: (Int) -> Bool) -> Int {
    var (low, high) = (0, max(0, count))
    while low < high {
      let mid = (low + high) / 2
      if isPast(mid) { high = mid } else { low = mid + 1 }
    }
    return low
  }

  static func resolve(
    _ overrides: [Override], _ covered: [(old: Range<Int>, new: Range<Int>)],
    side version: Version
  ) -> [(range: Range<Int>, style: Int)] {
    zip(overrides, covered).compactMap { override, lines in
      let range = version == .old ? lines.old : lines.new
      return range.isEmpty ? nil : (range, override.kind.style)
    }
  }

  static func override(of line: Int, in overrides: [(range: Range<Int>, style: Int)]) -> Int? {
    overrides.last { $0.range.contains(line) }?.style
  }

  static func refine(
    _ spans: [LineSpan], lines: Int, commentable: [(range: Range<Int>, index: Int)],
    overrides: [(range: Range<Int>, style: Int)]
  ) -> [LineSpan] {
    guard !commentable.isEmpty || !overrides.isEmpty else { return spans }
    var cuts = Set(spans.map(\.line))
    for group in commentable { cuts.formUnion([group.range.lowerBound, group.range.upperBound]) }
    for override in overrides {
      cuts.formUnion([override.range.lowerBound, override.range.upperBound])
    }
    var result: [LineSpan] = []
    var owner = -1
    var next = 0
    for start in cuts.filter({ $0 >= 0 && $0 < lines }).sorted() {
      while owner + 1 < spans.count, spans[owner + 1].line <= start { owner += 1 }
      while next < commentable.count, commentable[next].range.upperBound <= start { next += 1 }
      let base = owner >= 0 ? spans[owner] : LineSpan(line: start)
      result.append(
        LineSpan(
          line: start, style: base.style,
          otherNumber: base.otherNumber.map { $0 + start - base.line },
          markGroup: next < commentable.count && commentable[next].range.contains(start)
            ? commentable[next].index : nil,
          override: override(of: start, in: overrides)))
    }
    return result
  }
}
