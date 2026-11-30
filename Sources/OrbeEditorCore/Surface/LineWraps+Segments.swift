import Foundation

/// 行の段の数を、まとめて読む口——スクロールを共にする 2 面の対を、範囲ごとに揃えるために使う。
extension LineWraps {
  /// 段の数が同じ行の続き——行の数と、1 行あたりの段の数。
  public struct SegmentRun: Equatable, Sendable {
    public var lines: Int
    public var segments: Int

    public init(lines: Int, segments: Int) {
      self.lines = lines
      self.segments = segments
    }
  }

  /// 行を前から、段の数の続きとして読む口（字の無い段は読まない）。木の要素の単位で進み、行ごとには木を引かない。
  public struct SegmentReader {
    private var elements: SummaryTree<Element>.Elements
    /// 今の要素の、まだ読んでいない行の数（尽きたら 0）と、その 1 行あたりの段の数。
    private var left = 0
    private var segments = 1

    /// 行 `line`（`0...行の数`）から読む。
    public init(_ lines: LineWraps, from line: Int) {
      guard line < lines.lineCount else {
        elements = lines.tree.elements(from: lines.tree.count)
        return
      }
      let (index, before) = lines.tree.locate(line, by: \.lines)
      elements = lines.tree.elements(from: index)
      load()
      left -= line - before.lines
    }

    /// 続く `count` 行（残りの行の数以下）を、`runs` の末尾に足す。末尾の続きと段の数が同じなら、その続きを伸ばす。
    public mutating func read(_ count: Int, into runs: inout [SegmentRun]) {
      guard count > 0, left > 0 else { return }
      var count = count
      // 末尾の続きは手元に持ち、段の数が変わるたびに列へ積む（行ごとに列を書き換えない）。
      var last = runs.popLast() ?? SegmentRun(lines: 0, segments: segments)
      while count > 0, left > 0 {
        let taken = min(count, left)
        if last.segments == segments {
          last.lines += taken
        } else {
          if last.lines > 0 { runs.append(last) }
          last = SegmentRun(lines: taken, segments: segments)
        }
        left -= taken
        count -= taken
        if left == 0 { load() }
      }
      if last.lines > 0 { runs.append(last) }
    }

    private mutating func load() {
      guard let summary = elements.nextSummary() else { return left = 0 }
      left = summary.lines
      segments = summary.lines == 1 ? summary.segments : 1
    }
  }
}
