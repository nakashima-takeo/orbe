/// 区切り位置——追加だけ・削除だけの区間は、前後に同じ行がある分だけ、差分として等しいままずらせる。その中で、
/// 足した・消した塊の切れ目に最も合う位置へ寄せる。書き換えの区間は動かさない。
extension LineDiff {
  /// 区間を後ろから順に寄せる（直後の区間が後ろへ動いて空いた所まで使える）。差分が 1 つの塊をいくつかの区間に割っていれば、
  /// 1 つにつなぐ。つながない隣の区間との間には文脈を 1 行残し、本文の末尾の `tail` 行は越えない——改行で終わる本文
  /// どうしの末尾の空の行が区間に入ると、行単位のステージで末尾の改行が消えるため。
  static func alignedToBlocks(
    _ hunks: [LineHunk], _ old: [Line], _ new: [Line], tail: Int
  ) -> [LineHunk] {
    lazy var additions = Side(isAddition: true, text: new, other: old, tail: tail)
    lazy var deletions = Side(isAddition: false, text: old, other: new, tail: tail)
    var aligned: [LineHunk] = []
    var rest = hunks[...]
    while let last = rest.last {
      guard last.oldCount == 0 || last.newCount == 0 else {
        aligned.append(last)
        rest = rest.dropLast()
        continue
      }
      let isAddition = last.oldCount == 0
      let previous = rest.lastIndex { isAddition ? $0.oldCount > 0 : $0.newCount > 0 }
      let run = rest[(previous.map { $0 + 1 } ?? 0)...]
      rest = rest[..<run.startIndex]
      let side = isAddition ? additions : deletions
      aligned += side.aligned(run, after: rest.last, before: aligned.last)
    }
    return aligned.reversed()
  }

  /// 追加だけ・削除だけの 1 区間。反対側の本文の境 `position` に入る——境より前の行は `before` だけ、後ろの行は
  /// `after` だけ行番号がずれて、両側で対応する。
  private struct Block {
    var position: Int
    let before: Int
    let after: Int
    /// 差分として等しいままずらせる、いちばん前の位置（`after` だけで決まる）。
    let earliest: Int
    /// 差分として等しいままずらせる、いちばん後ろの位置（`before` だけで決まる）。
    let latest: Int
    /// この区間と、それより後ろに並ぶ区間の `earliest` のうち、いちばん前のもの。
    var foremost: Int

    /// 区間の行。
    var lines: Range<Int> { (position + before)..<(position + after) }

    /// この区間から、後ろに並ぶ区間 `last` までを 1 つにつないだもの（間の区間も含む。差分として等しい位置が無ければ nil）。
    func joined(through last: Block) -> Block? {
      guard last.earliest <= latest else { return nil }
      return Block(
        position: latest, before: before, after: last.after, earliest: last.earliest,
        latest: latest, foremost: last.earliest)
    }
  }

  /// 追加だけ（削除だけ）の区間を寄せる処理。`text` は区間の行がある側の本文（追加なら新しい側、削除なら古い側）、`other`
  /// は反対側の本文。
  private struct Side {
    private let isAddition: Bool
    private let text: [Line]
    private let other: [Line]
    private let tail: Int
    private let boundaries: BlockBoundaries

    init(isAddition: Bool, text: [Line], other: [Line], tail: Int) {
      self.isAddition = isAddition
      self.text = text
      self.other = other
      self.tail = tail
      boundaries = BlockBoundaries(text)
    }

    /// 並んだ区間 `run` を寄せたもの（後ろから順）。`previous` と `next` は、並びの前後の区間。
    func aligned(
      _ run: ArraySlice<LineHunk>, after previous: LineHunk?, before next: LineHunk?
    ) -> [LineHunk] {
      let lower = previous.map { otherLines(of: $0).upperBound + 1 } ?? 0
      let upper = next.map { otherLines(of: $0).lowerBound - 1 } ?? other.count - tail
      var aligned: [Block] = []
      for index in run.indices.reversed() {
        let from = index > run.startIndex ? otherLines(of: run[index - 1]).upperBound + 1 : lower
        var block = placed(
          self.block(run[index], in: lower...upper), from: from,
          to: aligned.last.map { $0.position - 1 } ?? upper)
        for offset in aligned.indices.reversed() {
          let last = aligned[offset]
          guard last.foremost <= block.latest else { break }
          guard let joined = block.joined(through: last) else { continue }
          let whole = placed(
            joined, from: from, to: offset > 0 ? aligned[offset - 1].position - 1 : upper)
          // つなぐと内側の境は無くなるので、残る外側の境だけを比べる。悪くなるなら、別々の塊か、塊の一部しか加えて
          // いないかなので、つながずにその先の区間も見る。
          let apart = block.lines.lowerBound..<last.lines.upperBound
          guard boundaries.score(of: whole.lines) <= boundaries.score(of: apart) else { continue }
          aligned.removeSubrange(offset...)
          block = whole
        }
        block.foremost = min(block.earliest, aligned.last?.foremost ?? block.earliest)
        aligned.append(block)
      }
      return aligned.map { block in
        let position = block.position..<block.position
        return isAddition
          ? LineHunk(old: position, new: block.lines) : LineHunk(old: block.lines, new: position)
      }
    }

    private func otherLines(of hunk: LineHunk) -> Range<Int> {
      isAddition ? hunk.oldLines : hunk.newLines
    }

    /// `hunk` と、`bounds` の中でずらせる範囲。
    private func block(_ hunk: LineHunk, in bounds: ClosedRange<Int>) -> Block {
      let lines = isAddition ? hunk.newLines : hunk.oldLines
      let position = otherLines(of: hunk).lowerBound
      let (before, after) = (lines.lowerBound - position, lines.upperBound - position)
      var earliest = position
      while earliest > bounds.lowerBound, other[earliest - 1] == text[earliest - 1 + after] {
        earliest -= 1
      }
      var latest = position
      while latest < bounds.upperBound, other[latest] == text[latest + before] { latest += 1 }
      return Block(
        position: position, before: before, after: after, earliest: earliest, latest: latest,
        foremost: earliest)
    }

    /// `block` を、`from` から `to` までの位置のうち、最も良い切れ目へずらしたもの。
    private func placed(_ block: Block, from: Int, to: Int) -> Block {
      let positions = max(block.earliest, from)...min(block.latest, to)
      let start = boundaries.bestStart(
        of: (positions.lowerBound + block.before)...(positions.upperBound + block.before),
        length: block.lines.count)
      var placed = block
      placed.position = start - block.before
      return placed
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
