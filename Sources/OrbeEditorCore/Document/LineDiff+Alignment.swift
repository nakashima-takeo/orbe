/// 区切り位置——追加だけ・削除だけの区間は、前後に同じ行がある分だけ、差分として等しいままずらせる。その中で、
/// 足した・消した塊の切れ目に最も合う位置へ寄せる。書き換えの区間は動かさない。
extension LineDiff {
  /// 区間を後ろから順に寄せる（次の区間が後ろへ動いて空いた所まで使える）。差分が 1 つの塊を 2 つの区間に割っていれば、
  /// 1 つにつなぐ。つながない隣の区間との間には文脈を 1 行残し、本文の末尾の `tail` 行は越えない——改行で終わる本文
  /// どうしの末尾の空の行が区間に入ると、行単位のステージで末尾の改行が消えるため。
  static func alignedToBlocks(
    _ hunks: [LineHunk], _ old: [Line], _ new: [Line], tail: Int
  ) -> [LineHunk] {
    lazy var oldSide = Side(\.oldLines, of: old, tail: tail)
    lazy var newSide = Side(\.newLines, of: new, tail: tail)
    var aligned: [LineHunk] = []
    for index in hunks.indices.reversed() {
      var hunk = hunks[index]
      if hunk.oldCount == 0 || hunk.newCount == 0 {
        let side = hunk.oldCount == 0 ? newSide : oldSide
        let previous = index > 0 ? hunks[index - 1] : nil
        hunk = side.aligned(hunk, after: previous, before: aligned.last)
        while let next = aligned.last, let touching = side.joined(hunk, next) {
          let whole = side.aligned(touching, after: previous, before: aligned.dropLast().last)
          // 1 つの塊が割れたのなら、どちらの区間も片方の端が塊の途中にあり、つなげば切れ目は悪くならない。どちらかより
          // 悪くなるなら、別々に足した・消した塊なのでつながない。
          guard side.score(of: whole) <= side.score(of: hunk),
            side.score(of: whole) <= side.score(of: next)
          else { break }
          aligned.removeLast()
          hunk = whole
        }
      }
      aligned.append(hunk)
    }
    return aligned.reversed()
  }

  /// 追加だけ・削除だけの区間が行を持つ側の本文（追加なら新しい側、削除なら古い側）。
  private struct Side {
    private let lines: KeyPath<LineHunk, Range<Int>>
    private let text: [Line]
    /// 区間を収める行の終わり。
    private let end: Int
    private let boundaries: BlockBoundaries

    init(_ lines: KeyPath<LineHunk, Range<Int>>, of text: [Line], tail: Int) {
      self.lines = lines
      self.text = text
      end = text.count - tail
      boundaries = BlockBoundaries(text)
    }

    /// `hunk` を、前後の区間との間に文脈を 1 行残す範囲で、最も良い切れ目へずらしたもの。
    func aligned(
      _ hunk: LineHunk, after previous: LineHunk?, before next: LineHunk?
    ) -> LineHunk {
      let range = hunk[keyPath: lines]
      let lower = previous.map { $0[keyPath: lines].upperBound + 1 } ?? 0
      let upper = next.map { $0[keyPath: lines].lowerBound - 1 } ?? end
      let starts = equivalentStarts(of: range, from: lower, to: upper)
      return hunk.shifted(
        by: boundaries.bestStart(of: starts, length: range.count) - range.lowerBound)
    }

    /// `hunk` と次の `next` がどちらも追加だけ（削除だけ）で、差分として等しいままずらして接するなら、1 つにつないだもの。
    func joined(_ hunk: LineHunk, _ next: LineHunk) -> LineHunk? {
      let (oldCount, newCount) = (hunk.oldCount + next.oldCount, hunk.newCount + next.newCount)
      guard oldCount == 0 || newCount == 0 else { return nil }
      let (range, nextRange) = (hunk[keyPath: lines], next[keyPath: lines])
      let last = equivalentStarts(
        of: range, from: range.lowerBound, to: nextRange.lowerBound
      ).upperBound
      let nextFirst = equivalentStarts(
        of: nextRange, from: range.upperBound, to: nextRange.upperBound
      ).lowerBound
      guard last + range.count >= nextFirst else { return nil }
      let shifted = hunk.shifted(by: last - range.lowerBound)
      return LineHunk(
        oldStart: shifted.oldStart, oldCount: oldCount, newStart: shifted.newStart,
        newCount: newCount)
    }

    /// 区間の始まりと終わりの境の悪さ（→ `BlockBoundaries.score(of:)`）。
    func score(of hunk: LineHunk) -> (depth: Int, seam: Int) {
      boundaries.score(of: hunk[keyPath: lines])
    }

    /// 行 `range` の追加・削除と差分として等しい区間の、始まりの行の範囲（区間は `lower` 行目から `upper` 行目の手前
    /// までに収める）。
    private func equivalentStarts(
      of range: Range<Int>, from lower: Int, to upper: Int
    ) -> ClosedRange<Int> {
      let length = range.count
      var first = range.lowerBound
      while first > lower, text[first - 1] == text[first - 1 + length] { first -= 1 }
      var last = range.lowerBound
      while last + length < upper, text[last] == text[last + length] { last += 1 }
      return first...last
    }
  }

  /// 本文の境（境 `i` は `i` 行目の直前で、最後の境は本文の終わり）が、塊の切れ目としてどれだけ良いか。
  private struct BlockBoundaries {
    /// 行の字下げの桁数（空白だけの行は nil）。
    private let indents: [Int?]
    /// 境より後ろの、最初の空白だけでない行の字下げの桁数（無ければ 0）。
    private let depths: [Int]

    init(_ lines: [Line]) {
      let indents = lines.map(Self.indent)
      var depths = [Int](repeating: 0, count: lines.count + 1)
      for index in lines.indices.reversed() { depths[index] = indents[index] ?? depths[index + 1] }
      self.indents = indents
      self.depths = depths
    }

    /// `length` 行の区間の始まりの候補 `starts` のうち、始まりと終わりの境が最も良いもの。同じなら後ろを選ぶ。
    func bestStart(of starts: ClosedRange<Int>, length: Int) -> Int {
      var best = starts.upperBound
      var bestScore = score(of: best..<(best + length))
      for start in (starts.lowerBound..<best).reversed() {
        let candidate = score(of: start..<(start + length))
        if candidate < bestScore { (best, bestScore) = (start, candidate) }
      }
      return best
    }

    /// 行 `range` の始まりと終わりの境の悪さ（小さいほど良い）。字下げの深さを、切れ目の悪さより先に比べる。
    func score(of range: Range<Int>) -> (depth: Int, seam: Int) {
      (
        depths[range.lowerBound] + depths[range.upperBound],
        seamPenalty(at: range.lowerBound) + seamPenalty(at: range.upperBound)
      )
    }

    /// 切れ目の悪さ。空行の直後か本文の終わりが最も良く、空行の手前がその次、字下げが次の行と同じか浅い行の直後が
    /// さらにその次で、字下げが次の行より深い行の直後（塊を閉じる行を切り離す）が最も悪い。本文の先頭は、本文が抜粋なら
    /// 直前の行が分からないので、次の行と字下げが同じである行の直後とみなす。
    private func seamPenalty(at boundary: Int) -> Int {
      guard boundary > 0 else { return 2 }
      guard boundary < indents.count, let before = indents[boundary - 1] else { return 0 }
      guard let after = indents[boundary] else { return 1 }
      return before > after ? 3 : 2
    }

    private static func indent(of line: Line) -> Int? {
      var column = 0
      for unit in line {
        switch unit {
        case 0x20: column += 1
        case 0x09: column += Indentation.fallback.unit - column % Indentation.fallback.unit
        case 0x0D: continue
        default: return column
        }
      }
      return nil
    }
  }
}

extension LineHunk {
  /// 両側を `lines` 行ずらしたもの。
  fileprivate func shifted(by lines: Int) -> LineHunk {
    LineHunk(
      oldStart: oldStart + lines, oldCount: oldCount, newStart: newStart + lines,
      newCount: newCount)
  }
}
