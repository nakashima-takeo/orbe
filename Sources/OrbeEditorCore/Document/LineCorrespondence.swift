/// 書き換え前後の行の対応——変更区間と、区間の中で結んだ対の行と、余りの区間（変更区間から対の行を除いた残り）。変わった字の、
/// 行の中の位置は持たない。
public struct LineCorrespondence: Equatable, Sendable {
  /// 変更区間（形は `LineDiff` の出力と同じ）。
  public let hunks: [LineHunk]
  /// 対の行（両側とも昇順）。
  public let pairs: [LinePair]
  /// 余りの区間。形は変更区間の列と同じで、対の行は区間の外の行（両側で 1 対 1）になる。
  public let remainders: [LineHunk]

  /// 比べの結果の対応。
  public init(_ comparison: LineComparison) {
    self.init(hunks: comparison.hunks, pairs: comparison.pairs.entries.map(\.row))
  }

  /// 変更区間 `hunks` と、その中の対 `pairs`（両側とも昇順で、両端は同じ区間に入る）の対応。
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

  /// 変更区間の中の、続く行のまとまり。
  public enum Block: Equatable, Sendable {
    /// 続く対の行（両側とも同じ数の続く行で、k 行目どうしが対）。
    case pairs(old: Range<Int>, new: Range<Int>)
    /// 余りの区間 1 つ（インラインでは、書き換え前の行、後の行の順に並べる）。
    case remainder(LineHunk)

    /// まとまりの両側の行。並列では、両側の k 行目どうしが同じ段に並び、行の少ない側はまとまりの後ろが空く。
    public var lines: LineHunk {
      switch self {
      case .pairs(let old, let new): LineHunk(old: old, new: new)
      case .remainder(let rest): rest
      }
    }
  }

  /// 変更区間ごとの、中の行のまとまり（`hunks` の順）。
  public var changes: Changes { Changes(hunks, pairs) }

  /// 変更区間 `hunk` の中の行のまとまり。
  public func blocks(in hunk: LineHunk) -> Blocks {
    var next = pairs.firstIndex(at: hunk.oldLines.lowerBound, orAfterOn: .old)
    return Blocks(hunk, pairs, from: &next)
  }

  /// 変更区間 `hunk` の余りの区間。
  public func remainders(of hunk: LineHunk) -> [LineHunk] {
    blocks(in: hunk).compactMap { if case .remainder(let rest) = $0 { rest } else { nil } }
  }

  /// 古い側の行 `old` と対の、新しい側の行（対の行でなければ nil）。
  public func newLine(pairedWithOld old: Int) -> Int? {
    let index = pairs.firstIndex(at: old, orAfterOn: .old)
    return index < pairs.count && pairs[index].old == old ? pairs[index].new : nil
  }

  /// 新しい側の行 `new` と対の、古い側の行（対の行でなければ nil）。
  public func oldLine(pairedWithNew new: Int) -> Int? {
    let index = pairs.firstIndex(at: new, orAfterOn: .new)
    return index < pairs.count && pairs[index].new == new ? pairs[index].old : nil
  }
}

extension LineCorrespondence {
  /// 変更区間ごとの `Blocks` の列。区間も対も昇順なので、どちらも前から 1 回だけ辿る（区間ごとに対を探さない）。
  public struct Changes: Sequence, IteratorProtocol {
    private var hunks: IndexingIterator<[LineHunk]>
    private let pairs: [LinePair]
    /// まだ渡していない最初の対の添字。
    private var nextPair = 0

    fileprivate init(_ hunks: [LineHunk], _ pairs: [LinePair]) {
      (self.hunks, self.pairs) = (hunks.makeIterator(), pairs)
    }

    public mutating func next() -> Blocks? {
      hunks.next().map { Blocks($0, pairs, from: &nextPair) }
    }
  }

  /// 変更区間 1 つの中の行のまとまりを、新しい側の順に並べた列。区間の中の行の順は、これだけが決める。まとまりは、取り出すときに
  /// 対から作る（区間ごとの配列を作らない）。
  public struct Blocks: Sequence, IteratorProtocol {
    /// 変更区間。
    public let hunk: LineHunk
    /// まだ取り出していない行と対。
    private var old: Range<Int>
    private var new: Range<Int>
    private var pairs: ArraySlice<LinePair>

    /// 対の列 `pairs` の `next` 番目以降から、区間 `hunk` に入る対を取り、`next` をその次へ進める。
    fileprivate init(_ hunk: LineHunk, _ pairs: [LinePair], from next: inout Int) {
      self.hunk = hunk
      (old, new) = (hunk.oldLines, hunk.newLines)
      while next < pairs.count, pairs[next].old < old.lowerBound { next += 1 }
      let start = next
      while next < pairs.count, pairs[next].old < old.upperBound { next += 1 }
      self.pairs = pairs[start..<next]
    }

    /// 区間の行を末尾から削った `lines` に、両側とも入る対の数。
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

    /// 先頭から、古い側の行 `oldEnd` と新しい側の行 `newEnd` の手前までを取り出す。
    private mutating func take(old oldEnd: Int, new newEnd: Int) -> LineHunk {
      defer { (old, new) = (oldEnd..<old.upperBound, newEnd..<new.upperBound) }
      return LineHunk(old: old.lowerBound..<oldEnd, new: new.lowerBound..<newEnd)
    }
  }
}

extension [LinePair] {
  /// 側 `side` の行が `line` 以降の最初の対の添字。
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
