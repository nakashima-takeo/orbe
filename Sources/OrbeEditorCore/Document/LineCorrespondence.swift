public struct LineCorrespondence: Equatable, Sendable {
  public let hunks: [LineHunk]
  public let pairs: [LinePair]
  public let remainders: [LineHunk]

  public init(_ comparison: LineComparison) {
    self.init(hunks: comparison.hunks, pairs: comparison.pairs.entries.map(\.row))
  }

  public init(hunks: [LineHunk] = [], pairs: [LinePair] = []) {
    self.hunks = hunks
    self.pairs = pairs
    guard !pairs.isEmpty else {
      remainders = hunks
      return
    }
    var remainders: [LineHunk] = []
    for blocks in Changes(hunks, pairs) {
      for case .remainder(let rest) in blocks { remainders.append(rest) }
    }
    self.remainders = remainders
  }

  public enum Block: Equatable, Sendable {
    case pairs(old: Range<Int>, new: Range<Int>)
    case remainder(LineHunk)

    public var lines: LineHunk {
      switch self {
      case .pairs(let old, let new): LineHunk(old: old, new: new)
      case .remainder(let rest): rest
      }
    }
  }

  public var changes: Changes { Changes(hunks, pairs) }

  public func blocks(in hunk: LineHunk) -> Blocks {
    var next = pairs.firstIndex(at: hunk.oldLines.lowerBound, orAfterOn: .old)
    return Blocks(hunk, pairs, from: &next)
  }

  public func remainders(of hunk: LineHunk) -> [LineHunk] {
    blocks(in: hunk).compactMap { if case .remainder(let rest) = $0 { rest } else { nil } }
  }

  public func newLine(pairedWithOld old: Int) -> Int? {
    let index = pairs.firstIndex(at: old, orAfterOn: .old)
    return index < pairs.count && pairs[index].old == old ? pairs[index].new : nil
  }

  public func oldLine(pairedWithNew new: Int) -> Int? {
    let index = pairs.firstIndex(at: new, orAfterOn: .new)
    return index < pairs.count && pairs[index].new == new ? pairs[index].old : nil
  }
}

extension LineCorrespondence {
  public struct Changes: Sequence, IteratorProtocol {
    private var hunks: IndexingIterator<[LineHunk]>
    private let pairs: [LinePair]
    private var nextPair = 0

    fileprivate init(_ hunks: [LineHunk], _ pairs: [LinePair]) {
      (self.hunks, self.pairs) = (hunks.makeIterator(), pairs)
    }

    public mutating func next() -> Blocks? {
      hunks.next().map { Blocks($0, pairs, from: &nextPair) }
    }
  }

  public struct Blocks: Sequence, IteratorProtocol {
    public let hunk: LineHunk
    private var old: Range<Int>
    private var new: Range<Int>
    private var pairs: ArraySlice<LinePair>

    fileprivate init(_ hunk: LineHunk, _ pairs: [LinePair], from next: inout Int) {
      self.hunk = hunk
      (old, new) = (hunk.oldLines, hunk.newLines)
      while next < pairs.count, pairs[next].old < old.lowerBound { next += 1 }
      let start = next
      while next < pairs.count, pairs[next].old < old.upperBound { next += 1 }
      self.pairs = pairs[start..<next]
    }

    public func pairCount(in lines: LineHunk) -> Int {
      let (old, new) = (lines.oldLines, lines.newLines)
      return pairs.prefix { $0.old < old.upperBound && $0.new < new.upperBound }.count
    }

    public mutating func next() -> Block? {
      guard let first = pairs.first else {
        guard !old.isEmpty || !new.isEmpty else { return nil }
        return .remainder(take(old: old.upperBound, new: new.upperBound))
      }
      guard old.lowerBound == first.old, new.lowerBound == first.new else {
        return .remainder(take(old: first.old, new: first.new))
      }
      var count = 1
      while count < pairs.count,
        pairs[pairs.startIndex + count] == LinePair(old: first.old + count, new: first.new + count)
      { count += 1 }
      pairs = pairs.dropFirst(count)
      let taken = take(old: first.old + count, new: first.new + count)
      return .pairs(old: taken.oldLines, new: taken.newLines)
    }

    private mutating func take(old oldEnd: Int, new newEnd: Int) -> LineHunk {
      defer { (old, new) = (oldEnd..<old.upperBound, newEnd..<new.upperBound) }
      return LineHunk(old: old.lowerBound..<oldEnd, new: new.lowerBound..<newEnd)
    }
  }
}

extension [LinePair] {
  fileprivate func firstIndex(at line: Int, orAfterOn side: LinePair.Side) -> Int {
    var (low, high) = (0, count)
    while low < high {
      let middle = (low + high) / 2
      let own = side == .old ? self[middle].old : self[middle].new
      if own >= line { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
