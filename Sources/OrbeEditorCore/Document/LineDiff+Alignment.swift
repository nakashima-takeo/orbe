extension LineDiff {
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

  private struct Block {
    var position: Int
    let before: Int
    let after: Int
    let earliest: Int
    let latest: Int
    var foremost: Int

    var lines: Range<Int> { (position + before)..<(position + after) }

    func joined(through last: Block) -> Block? {
      guard last.earliest <= latest else { return nil }
      return Block(
        position: latest, before: before, after: last.after, earliest: last.earliest,
        latest: latest, foremost: last.earliest)
    }
  }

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

  private struct BlockBoundaries {
    private let indents: [Int?]
    private let depths: [Int]

    init(_ lines: [Line]) {
      let indents = lines.map(Self.indent)
      var depths = [Int](repeating: 0, count: lines.count + 1)
      for index in lines.indices.reversed() { depths[index] = indents[index] ?? depths[index + 1] }
      self.indents = indents
      self.depths = depths
    }

    func bestStart(of starts: ClosedRange<Int>, length: Int) -> Int {
      var best = starts.upperBound
      var bestScore = score(of: best..<(best + length))
      for start in (starts.lowerBound..<best).reversed() {
        let candidate = score(of: start..<(start + length))
        if candidate < bestScore { (best, bestScore) = (start, candidate) }
      }
      return best
    }

    func score(of range: Range<Int>) -> (depth: Int, seam: Int) {
      (
        depths[range.lowerBound] + depths[range.upperBound],
        seamPenalty(at: range.lowerBound) + seamPenalty(at: range.upperBound)
      )
    }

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
