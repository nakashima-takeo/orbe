import Foundation

/// 字の無い段の数が同じ行の続き——行の数と、1 行あたりの数。
struct BlankRun: TreeElement, Sendable {
  let lines: Int
  let each: Int

  var summary: BlankSummary { BlankSummary(lines: lines, blank: lines * each) }
}

/// 字の無い段の木の要約——行の数と、字の無い段の数の合計。
struct BlankSummary: TreeSummary {
  var lines: Int
  var blank: Int

  static let zero = BlankSummary(lines: 0, blank: 0)

  static func + (lhs: BlankSummary, rhs: BlankSummary) -> BlankSummary {
    BlankSummary(lines: lhs.lines + rhs.lines, blank: lhs.blank + rhs.blank)
  }
}

/// 字の無い段の木を読む・書く口。木を持つのは、0 でない行が在る間だけ。
extension LineWraps {
  /// 行 `line`（`0..<行の数`）より上の、字の無い段の数の合計。
  func blankSegments(before line: Int) -> Int {
    guard let blanks else { return 0 }
    let (index, before) = blanks.locate(line, by: \.lines)
    return before.blank + (line - before.lines) * blanks[index].each
  }

  /// 字の無い段の数を書く——`edits` は、行の区間（昇順で重ならない）と、その区間のどの行にも置く数。書くのは、最初の
  /// 区間から最後の区間までの要素を 1 度読んで組み直した、1 回の置き換え（同じ数が続く行は、要素 1 つにまとまる）。
  public mutating func setBlankSegments(_ edits: [(lines: Range<Int>, blank: Int)]) {
    guard let head = edits.first, let tail = edits.last else { return }
    precondition(
      head.lines.lowerBound >= 0 && tail.lines.upperBound <= lineCount, "行の区間が木の外")
    if blanks == nil {
      guard edits.contains(where: { $0.blank != 0 }) else { return }
      blanks = SummaryTree([BlankRun(lines: lineCount, each: 0)])
    }
    rewriteBlanks(edits.map { BlankEdit(lines: $0.lines, count: $0.lines.count, blank: $0.blank) })
  }

  /// 行の数が変わる置き換え——区間ごとに、その行を、字の無い段の数が 0 の `count` 行に置き換える（`edits` は昇順で
  /// 重ならない）。
  mutating func replaceBlankLines(_ edits: some Sequence<(lines: Range<Int>, count: Int)>) {
    guard blanks != nil else { return }
    rewriteBlanks(edits.map { BlankEdit(lines: $0.lines, count: $0.count, blank: 0) })
  }

  /// 行の区間 `lines` を、字の無い段の数が `blank` の `count` 行に置き換える。
  private struct BlankEdit {
    let lines: Range<Int>
    let count: Int
    let blank: Int
  }

  /// 区間ごとに置き換える（`edits` は昇順で重ならない）。どの行も 0 になれば、木を捨てる。
  private mutating func rewriteBlanks(_ edits: [BlankEdit]) {
    guard var runs = blanks, let head = edits.first, let tail = edits.last else { return }
    let total = runs.summary.lines
    precondition(total > 0, "字の無い段の木は、行を持つ")
    // 置き換える要素は、最初の区間の 1 行前から、最後の区間の 1 行後まで（隣の続きと同じ数なら、1 つにまとめる）。
    let first = runs.locate(min(max(0, head.lines.lowerBound - 1), total - 1), by: \.lines).index
    let end = runs.locate(min(tail.lines.upperBound, total - 1), by: \.lines).index + 1
    var line = runs.prefix(upTo: first).lines
    let last = end < runs.count ? runs.prefix(upTo: end).lines : total
    var builder = RunBuilder()
    var reader = RunReader(runs.elements(from: first))
    for edit in edits {
      reader.take(edit.lines.lowerBound - line, into: &builder)
      reader.skip(edit.lines.count)
      builder.append(lines: edit.count, each: edit.blank)
      line = edit.lines.upperBound
    }
    reader.take(last - line, into: &builder)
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
