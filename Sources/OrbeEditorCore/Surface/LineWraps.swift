import Foundation

public struct WrappedLine: Equatable, Sendable {
  public var starts: [ShownOffset]
  public var indent: Float
  public var ends: [ShownOffset]

  public init(starts: [ShownOffset], indent: Float, ends: [ShownOffset]) {
    self.starts = starts
    self.indent = indent
    self.ends = ends
  }

  public var segments: Int { starts.count + 1 }

  public func start(of segment: Int) -> ShownOffset { segment == 0 ? 0 : starts[segment - 1] }

  public func segment(at offset: ShownOffset, upstream: Bool = false) -> Int {
    var low = 0
    var high = starts.count
    while low < high {
      let mid = (low + high) / 2
      let start = starts[mid]
      if start < offset || (start == offset && !upstream) { low = mid + 1 } else { high = mid }
    }
    return low
  }
}

public struct LineWraps: Sendable {
  enum Kind: Sendable {
    case wrapped(WrappedLine)
    case plain(Int)
  }

  struct Element: TreeElement, Sendable {
    let kind: Kind
    let summary: Summary

    init(_ kind: Kind) {
      self.kind = kind
      switch kind {
      case .wrapped(let line): summary = Summary(lines: 1, segments: line.segments)
      case .plain(let count): summary = Summary(lines: count, segments: count)
      }
    }
  }

  struct Summary: TreeSummary {
    var lines: Int
    var segments: Int

    static let zero = Summary(lines: 0, segments: 0)

    static func + (lhs: Summary, rhs: Summary) -> Summary {
      Summary(lines: lhs.lines + rhs.lines, segments: lhs.segments + rhs.segments)
    }
  }

  private(set) var tree: SummaryTree<Element>
  var blanks: SummaryTree<BlankRun>?

  public init(lines: [WrappedLine?]) {
    tree = SummaryTree(Self.elements(lines))
  }

  public var lineCount: Int { tree.summary.lines }
  public var height: Int { tree.summary.segments + (blanks?.summary.blank ?? 0) }
  public var elementCount: Int { tree.count + (blanks?.count ?? 0) }

  public var hasBlankSegments: Bool { blanks != nil }

  public func height(before line: Int) -> Int {
    guard line > 0 else { return line }
    guard line < lineCount else { return height + line - lineCount }
    return segments(before: line) + blankSegments(before: line)
  }

  public func height(ofLine line: Int) -> Int {
    guard line >= 0, line < lineCount else { return 1 }
    return segments(ofLine: line) + blankSegments(ofLine: line)
  }

  public func segments(ofLine line: Int) -> Int {
    guard line >= 0, line < lineCount else { return 1 }
    let element = tree.locateElement(line, by: \.lines).summary
    return element.lines == 1 ? element.segments : 1
  }

  public func blankSegments(ofLine line: Int) -> Int {
    guard let blanks, line >= 0, line < lineCount else { return 0 }
    let run = blanks.locateElement(line, by: \.lines).summary
    return run.blank / run.lines
  }

  public func wrap(ofLine line: Int) -> WrappedLine? {
    guard line >= 0, line < lineCount else { return nil }
    let (index, _) = tree.locate(line, by: \.lines)
    if case .wrapped(let wrapped) = tree[index].kind { return wrapped }
    return nil
  }

  public func line(atHeight unit: Int) -> (line: Int, offset: Int) {
    guard unit >= 0 else { return (unit, 0) }
    guard unit < height else { return (lineCount + unit - height, 0) }
    guard blanks != nil else { return line(atSegment: unit) }
    let last = tree.summary.segments - 1
    var high = line(atSegment: min(unit, last)).line
    let floor = unit - blankSegments(before: high)
    var low = floor > 0 ? line(atSegment: min(floor, last)).line : 0
    while low < high {
      let middle = (low + high + 1) / 2
      if height(before: middle) <= unit { low = middle } else { high = middle - 1 }
    }
    return (low, unit - height(before: low))
  }

  public mutating func replace(_ lines: Range<Int>, with replacement: [WrappedLine?]) {
    precondition(lines.lowerBound >= 0 && lines.upperBound <= lineCount, "行の区間が木の外")
    if replacement.count != lines.count { replaceBlankLines([(lines, replacement.count)]) }
    let (low, high) = (lines.lowerBound, lines.upperBound)
    var first = low < lineCount ? tree.locate(low, by: \.lines).index : tree.count
    var end = high > low ? tree.locate(high - 1, by: \.lines).index + 1 : first
    if end == first, first < tree.count, low > tree.prefix(upTo: first).lines { end += 1 }
    if first > 0, isPlain(first - 1) { first -= 1 }
    if end < tree.count, isPlain(end) { end += 1 }
    let head = low - tree.prefix(upTo: first).lines
    let tail = (end < tree.count ? tree.prefix(upTo: end).lines : lineCount) - high
    var builder = Builder()
    builder.append(plain: head)
    for line in replacement { builder.append(line) }
    builder.append(plain: tail)
    tree.replaceSubrange(first..<end, with: builder.elements)
  }

  public mutating func replace(_ edits: [(lines: Range<Int>, with: [WrappedLine?])]) {
    guard !edits.isEmpty else { return }
    guard edits.count * 64 >= tree.count else {
      for edit in edits.reversed() { replace(edit.lines, with: edit.with) }
      return
    }
    replaceBlankLines(
      edits.lazy.filter { $0.with.count != $0.lines.count }.map { ($0.lines, $0.with.count) })
    var builder = Builder()
    var reader = Reader(tree.elements(from: 0))
    var line = 0
    for edit in edits {
      reader.take(edit.lines.lowerBound - line, into: &builder)
      reader.skip(edit.lines.count)
      for wrapped in edit.with { builder.append(wrapped) }
      line = edit.lines.upperBound
    }
    reader.take(lineCount - line, into: &builder)
    tree = SummaryTree(builder.elements)
  }

  public mutating func resetHeights() { blanks = nil }

  private func isPlain(_ index: Int) -> Bool {
    if case .plain = tree[index].kind { return true }
    return false
  }

  private func segments(before line: Int) -> Int {
    let before = tree.locate(line, by: \.lines).before
    return before.segments + line - before.lines
  }

  private func line(atSegment segment: Int) -> (line: Int, offset: Int) {
    let found = tree.locateElement(segment, by: \.segments)
    let before = found.before
    guard found.summary.segments > found.summary.lines else {
      return (before.lines + segment - before.segments, 0)
    }
    return (before.lines, segment - before.segments)
  }

  private static func elements(_ lines: some Collection<WrappedLine?>) -> [Element] {
    var builder = Builder()
    for line in lines { builder.append(line) }
    return builder.elements
  }

  private struct Builder {
    private var done: [Element] = []
    private var plain = 0

    mutating func append(plain count: Int) { plain += count }

    mutating func append(_ line: WrappedLine?) {
      guard let line else { return plain += 1 }
      flush()
      done.append(Element(.wrapped(line)))
    }

    private mutating func flush() {
      if plain > 0 { done.append(Element(.plain(plain))) }
      plain = 0
    }

    var elements: [Element] {
      mutating get {
        flush()
        return done
      }
    }
  }

  private struct Reader {
    private var iterator: SummaryTree<Element>.Elements
    private var current: Kind?
    private var left = 0

    init(_ iterator: SummaryTree<Element>.Elements) { self.iterator = iterator }

    mutating func take(_ count: Int, into builder: inout Builder) {
      read(count, into: &builder, copies: true)
    }

    mutating func skip(_ count: Int) {
      var unused = Builder()
      read(count, into: &unused, copies: false)
    }

    private mutating func read(_ count: Int, into builder: inout Builder, copies: Bool) {
      var count = count
      while count > 0 {
        if left == 0 {
          guard let element = iterator.next() else { return }
          current = element.kind
          left = element.summary.lines
        }
        let taken = min(count, left)
        if copies {
          switch current {
          case .wrapped(let line): builder.append(line)
          case .plain: builder.append(plain: taken)
          case nil: break
          }
        }
        left -= taken
        count -= taken
      }
    }
  }
}

extension LineWraps {
  public struct Cursor {
    private var wraps: SummaryTree<Element>.Elements
    private var runs: SummaryTree<BlankRun>.Elements?
    private var wrapLeft = 0
    private var runLeft = Int.max
    private var blank = 0
    public private(set) var count = 0
    public private(set) var segments = 1
    public private(set) var height = 1

    public init(_ lines: LineWraps, from line: Int) {
      guard line < lines.lineCount else {
        wraps = lines.tree.elements(from: lines.tree.count)
        return
      }
      let (index, before) = lines.tree.locate(line, by: \.lines)
      wraps = lines.tree.elements(from: index)
      if let blanks = lines.blanks {
        let (run, passed) = blanks.locate(line, by: \.lines)
        runs = blanks.elements(from: run)
        loadRun()
        runLeft -= line - passed.lines
      }
      loadWrap()
      wrapLeft -= line - before.lines
      count = min(wrapLeft, runLeft)
    }

    public mutating func advance(_ lines: Int) {
      wrapLeft -= lines
      if wrapLeft == 0 { loadWrap() }
      if runs != nil {
        runLeft -= lines
        if runLeft == 0 { loadRun() }
      }
      count = min(wrapLeft, runLeft)
    }

    private mutating func loadWrap() {
      guard let summary = wraps.nextSummary() else { return wrapLeft = 0 }
      wrapLeft = summary.lines
      segments = summary.lines == 1 ? summary.segments : 1
      height = segments + blank
    }

    private mutating func loadRun() {
      guard let run = runs?.next() else { return runLeft = 0 }
      runLeft = run.lines
      blank = run.each
      height = segments + blank
    }
  }
}
