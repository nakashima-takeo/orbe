import Foundation

/// 字の無い段の数が同じ行の続き——行の数と、1 行あたりの数。
public struct BlankRun: TreeElement, Equatable, Sendable {
  public let lines: Int
  public let each: Int

  public init(lines: Int, each: Int) {
    self.lines = lines
    self.each = each
  }

  public var summary: BlankSummary { BlankSummary(lines: lines, blank: lines * each) }
}

/// 字の無い段の木の要約——行の数と、字の無い段の数の合計。
public struct BlankSummary: TreeSummary {
  public var lines: Int
  public var blank: Int

  public static let zero = BlankSummary(lines: 0, blank: 0)

  public static func + (lhs: BlankSummary, rhs: BlankSummary) -> BlankSummary {
    BlankSummary(lines: lhs.lines + rhs.lines, blank: lhs.blank + rhs.blank)
  }
}

/// 字の無い段の木を読む・書く口。木を持つのは、0 でない行が在る間だけ。
extension LineWraps {
  /// 行 `line`（`0..<行の数`）より上の、字の無い段の数の合計。
  func blankSegments(before line: Int) -> Int {
    guard let blanks else { return 0 }
    let found = blanks.locateElement(line, by: \.lines)
    let each = found.summary.blank / found.summary.lines
    return found.before.blank + (line - found.before.lines) * each
  }

  /// 行 `lines` の字の無い段の数を、続きの列 `runs`（上から。行の数の合計は `lines` の長さ）に置き換える。前と違う行が
  /// 在ったかを返す（無ければ、木に触らない）。書くのは、区間に掛かる要素を 1 度読んで組み直した、1 回の置き換え（同じ数が
  /// 続く行は、要素 1 つにまとまる）。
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

  /// 行の数が変わる置き換え——区間ごとに、その行を、字の無い段の数が 0 の `count` 行に置き換える（`edits` は昇順で
  /// 重ならない）。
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

  /// 行 `span` に掛かる要素を、組み直した続きに置き換える。`build` は、`span` の頭に居る読む口を `span` の尻まで進め、
  /// その行の新しい続きを積む。どの行も 0 になれば、木を捨てる。
  private mutating func rewriteBlanks(
    _ span: Range<Int>, _ build: (inout RunReader, inout RunBuilder) -> Void
  ) {
    guard var runs = blanks else { return }
    let total = runs.summary.lines
    precondition(total > 0, "字の無い段の木は、行を持つ")
    // 置き換える要素は、区間の 1 行前から、区間の 1 行後まで（隣の続きと同じ数なら、1 つにまとめる）。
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

  /// 続きの列を組む。同じ数の続きが隣り合えば、1 つにまとめる。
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

    /// 続きの列 `runs` を足す。間の続きは、列のまま写す。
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

  /// 続きを前から行の数で読む（続きの途中で切って読める）。
  private struct RunReader {
    private var iterator: SummaryTree<BlankRun>.Elements
    private var each = 0
    private var left = 0

    init(_ iterator: SummaryTree<BlankRun>.Elements) { self.iterator = iterator }

    /// 次の `count` 行を `builder` へ写す。
    mutating func take(_ count: Int, into builder: inout RunBuilder) {
      var count = count
      while count > 0, load() {
        let taken = min(count, left)
        builder.append(lines: taken, each: each)
        left -= taken
        count -= taken
      }
    }

    /// 続く行が、続き `run` と同じ数か（その行の数だけ進む。足りなければ false）。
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

    /// 次の `count` 行を読み飛ばす。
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
