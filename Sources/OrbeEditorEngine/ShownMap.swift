import OrbeEditorCore

struct SegmentRange: Equatable {
  var start: ShownOffset
  var end: ShownOffset?

  init(_ segment: Int, of wrap: WrappedLine?) {
    start = wrap?.start(of: segment) ?? 0
    end = wrap.flatMap { segment + 1 < $0.segments ? $0.start(of: segment + 1) : nil }
  }

  static let whole = SegmentRange(0, of: nil)

  func holds(_ offset: ShownOffset, upstream: Bool) -> Bool {
    guard offset >= start, !(offset == start && start > 0 && upstream) else { return false }
    return end.map { offset < $0 || (offset == $0 && upstream) } ?? true
  }

  func part(of range: Range<ShownOffset>) -> Range<ShownOffset>? {
    let lower = max(range.lowerBound, start)
    let upper = end.map { min($0, range.upperBound) } ?? range.upperBound
    return lower < upper ? (lower..<upper).relative(to: start) : nil
  }

  func units(in shown: LineShaper.Displayed) -> Range<ShownOffset> { start..<(end ?? shown.end) }
}

struct ShownMap: Hashable {
  struct Insertion: Hashable {
    let column: Int
    var shown: Range<ShownOffset>
  }

  static let identity = ShownMap()

  private(set) var insertions: [Insertion] = []

  init() {}

  init(_ spans: ArraySlice<InsertedCharacters.Span>) {
    var added = 0
    for span in spans where !span.text.isEmpty {
      let column = span.columns.lowerBound
      let start = ShownOffset(column + added)
      added += span.text.count
      let shown = start..<start + span.text.count
      if let last = insertions.last, last.column == column {
        insertions[insertions.count - 1].shown = last.shown.lowerBound..<shown.upperBound
      } else {
        insertions.append(Insertion(column: column, shown: shown))
      }
    }
  }

  func shown(ofColumn column: Int, upstream: Bool = false) -> ShownOffset {
    let index = first { $0.column > column || (upstream && $0.column == column) }
    guard index > 0 else { return ShownOffset(column) }
    let last = insertions[index - 1]
    return last.shown.upperBound + (column - last.column)
  }

  func column(at offset: ShownOffset) -> Int {
    let index = first { $0.shown.lowerBound > offset }
    guard index > 0 else { return offset.index }
    let last = insertions[index - 1]
    return last.column + max(0, last.shown.upperBound.distance(to: offset))
  }

  func shown(ofColumns columns: Range<Int>, in segment: SegmentRange) -> [Range<ShownOffset>] {
    guard !columns.isEmpty else { return [] }
    let upper = shown(ofColumn: columns.upperBound, upstream: true)
    let end = segment.end.map { min(upper, $0) } ?? upper
    var start = max(shown(ofColumn: columns.lowerBound), segment.start)
    var pieces: [Range<ShownOffset>] = []
    for insertion in insertions[first(where: { $0.shown.upperBound > start })...] {
      guard start < end, insertion.shown.lowerBound < end else { break }
      if start < insertion.shown.lowerBound { pieces.append(start..<insertion.shown.lowerBound) }
      start = insertion.shown.upperBound
    }
    if start < end { pieces.append(start..<end) }
    return pieces.map { $0.relative(to: segment.start) }
  }

  func text(around offset: ShownOffset) -> Range<ShownOffset> {
    let next = first { $0.shown.lowerBound > offset }
    let lower = next > 0 ? insertions[next - 1].shown.upperBound : 0
    return lower..<(next < insertions.count ? insertions[next].shown.lowerBound : ShownOffset(.max))
  }

  func insertions(in range: Range<ShownOffset>) -> ArraySlice<Insertion> {
    let low = first { $0.shown.upperBound > range.lowerBound }
    return insertions[low..<max(low, first { $0.shown.lowerBound >= range.upperBound })]
  }

  private func first(where reaches: (Insertion) -> Bool) -> Int {
    var (low, high) = (0, insertions.count)
    while low < high {
      let middle = (low + high) / 2
      if reaches(insertions[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}

extension ShownMap {
  struct Target: Equatable {
    var column: Int
    var inserted: Int?
  }

  func target(at offset: ShownOffset) -> Target {
    guard let insertion = insertion(at: offset), offset < insertion.shown.upperBound else {
      return Target(column: column(at: offset))
    }
    return Target(
      column: insertion.column, inserted: insertion.shown.lowerBound.distance(to: offset))
  }

  func shown(of target: Target) -> ShownOffset {
    let start = shown(ofColumn: target.column, upstream: true)
    guard let inserted = target.inserted, let insertion = insertion(at: start),
      inserted < insertion.shown.count
    else { return shown(ofColumn: target.column) }
    return start + inserted
  }

  func caret(at offset: ShownOffset, in segment: SegmentRange) -> (column: Int, upstream: Bool) {
    guard let insertion = insertion(at: offset) else {
      return (column(at: offset), offset == segment.end)
    }
    let (lower, upper) = (insertion.shown.lowerBound, insertion.shown.upperBound)
    let isBefore = segment.holds(lower, upstream: true)
    let isNearer = lower.distance(to: offset) <= offset.distance(to: upper)
    return (
      insertion.column, isBefore == segment.holds(upper, upstream: false) ? isNearer : isBefore
    )
  }

  func insertion(at offset: ShownOffset) -> Insertion? {
    let index = first { $0.shown.upperBound >= offset }
    guard index < insertions.count, insertions[index].shown.lowerBound <= offset else { return nil }
    return insertions[index]
  }
}
