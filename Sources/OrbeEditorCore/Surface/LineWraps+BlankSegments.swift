import Foundation

public struct BlankRun: TreeElement, Equatable, Sendable {
  public let lines: Int
  public let each: Int

  public init(lines: Int, each: Int) {
    self.lines = lines
    self.each = each
  }

  public var summary: BlankSummary { BlankSummary(lines: lines, blank: lines * each) }
}

public struct BlankSummary: TreeSummary {
  public var lines: Int
  public var blank: Int

  public static let zero = BlankSummary(lines: 0, blank: 0)

  public static func + (lhs: BlankSummary, rhs: BlankSummary) -> BlankSummary {
    BlankSummary(lines: lhs.lines + rhs.lines, blank: lhs.blank + rhs.blank)
  }
}

extension LineWraps {
  func blankSegments(before line: Int) -> Int {
    guard let blanks else { return 0 }
    let found = blanks.locateElement(line, by: \.lines)
    let each = found.summary.blank / found.summary.lines
    return found.before.blank + (line - found.before.lines) * each
  }

  public mutating func setBlankSegments(_ lines: Range<Int>, _ runs: [BlankRun]) -> Bool {
    precondition(lines.lowerBound >= 0 && lines.upperBound <= lineCount, "行の区間が木の外")
    assert(runs.reduce(0) { $0 + $1.lines } == lines.count, "続きの列の行の数は、区間の長さ")
    guard !lines.isEmpty else { return false }
    if let blanks {
      let (index, before) = blanks.locate(lines.lowerBound, by: \.lines)
      var reader = RunReader(blanks.elements(from: index))
      reader.skip(lines.lowerBound - before.lines)
      guard !runs.allSatisfy({ reader.matches($0) }) else { return false }
    } else {
      guard runs.contains(where: { $0.each != 0 }) else { return false }
      blanks = SummaryTree([BlankRun(lines: lineCount, each: 0)])
    }
    rewriteBlanks(lines) { reader, builder in
      reader.skip(lines.count)
      builder.append(runs)
    }
    return true
  }

  mutating func replaceBlankLines(_ edits: some Sequence<(lines: Range<Int>, count: Int)>) {
    guard blanks != nil else { return }
    let edits = Array(edits)
    guard let head = edits.first, let tail = edits.last else { return }
    rewriteBlanks(head.lines.lowerBound..<tail.lines.upperBound) { reader, builder in
      var line = head.lines.lowerBound
      for edit in edits {
        reader.take(edit.lines.lowerBound - line, into: &builder)
        reader.skip(edit.lines.count)
        builder.append(lines: edit.count, each: 0)
        line = edit.lines.upperBound
      }
    }
  }

  private mutating func rewriteBlanks(
    _ span: Range<Int>, _ build: (inout RunReader, inout RunBuilder) -> Void
  ) {
    guard var runs = blanks else { return }
    let total = runs.summary.lines
    precondition(total > 0, "字の無い段の木は、行を持つ")
    let first = runs.locate(min(max(0, span.lowerBound - 1), total - 1), by: \.lines).index
    let end = runs.locate(min(span.upperBound, total - 1), by: \.lines).index + 1
    let head = runs.prefix(upTo: first).lines
    let last = end < runs.count ? runs.prefix(upTo: end).lines : total
    var builder = RunBuilder()
    var reader = RunReader(runs.elements(from: first))
    reader.take(span.lowerBound - head, into: &builder)
    build(&reader, &builder)
    reader.take(last - span.upperBound, into: &builder)
    runs.replaceSubrange(first..<end, with: builder.runs)
    blanks = runs.summary.blank == 0 ? nil : runs
  }

  private struct RunBuilder {
    private var done: [BlankRun] = []
    private var lines = 0
    private var each = 0

    mutating func append(lines count: Int, each value: Int) {
      guard count > 0 else { return }
      if value != each { flush() }
      each = value
      lines += count
    }

    mutating func append(_ runs: [BlankRun]) {
      guard let first = runs.first, let last = runs.last else { return }
      append(lines: first.lines, each: first.each)
      guard runs.count > 1 else { return }
      flush()
      done.append(contentsOf: runs[1..<runs.count - 1])
      append(lines: last.lines, each: last.each)
    }

    private mutating func flush() {
      if lines > 0 { done.append(BlankRun(lines: lines, each: each)) }
      lines = 0
    }

    var runs: [BlankRun] {
      mutating get {
        flush()
        return done
      }
    }
  }

  private struct RunReader {
    private var iterator: SummaryTree<BlankRun>.Elements
    private var each = 0
    private var left = 0

    init(_ iterator: SummaryTree<BlankRun>.Elements) { self.iterator = iterator }

    mutating func take(_ count: Int, into builder: inout RunBuilder) {
      var count = count
      while count > 0, load() {
        let taken = min(count, left)
        builder.append(lines: taken, each: each)
        left -= taken
        count -= taken
      }
    }

    mutating func matches(_ run: BlankRun) -> Bool {
      var count = run.lines
      while count > 0 {
        guard load(), each == run.each else { return false }
        let taken = min(count, left)
        left -= taken
        count -= taken
      }
      return true
    }

    mutating func skip(_ count: Int) {
      var count = count
      while count > 0, load() {
        let taken = min(count, left)
        left -= taken
        count -= taken
      }
    }

    private mutating func load() -> Bool {
      if left > 0 { return true }
      guard let run = iterator.next() else { return false }
      (each, left) = (run.each, run.lines)
      return true
    }
  }
}
