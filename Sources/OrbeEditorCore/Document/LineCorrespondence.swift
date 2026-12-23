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
    remainders = hunks.flatMap { Self.remainders(of: $0, pairs) }
  }

  /// 変更区間の中の、続く行のまとまり。
  public enum Block: Equatable, Sendable {
    /// 続く対の行（両側とも同じ数の続く行で、k 行目どうしが対）。
    case pairs(old: Range<Int>, new: Range<Int>)
    /// 余りの区間 1 つ（行は、書き換え前の行、後の行の順に並べる）。
    case remainder(LineHunk)
  }

  /// 変更区間 `hunk` の中の行のまとまりを、新しい側の順に並べたもの。区間の中の行の順は、これだけが決める。
  public func blocks(in hunk: LineHunk) -> [Block] { Self.blocks(in: hunk, pairs) }

  /// 変更区間 `hunk` の余りの区間。
  public func remainders(of hunk: LineHunk) -> [LineHunk] { Self.remainders(of: hunk, pairs) }

  private static func remainders(of hunk: LineHunk, _ pairs: [LinePair]) -> [LineHunk] {
    blocks(in: hunk, pairs).compactMap {
      if case .remainder(let rest) = $0 { rest } else { nil }
    }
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

  /// 両側とも区間 `hunk` に入る対の数。
  public func pairCount(in hunk: LineHunk) -> Int {
    let (old, new) = (hunk.oldLines, hunk.newLines)
    let first = max(
      pairs.firstIndex(at: old.lowerBound, orAfterOn: .old),
      pairs.firstIndex(at: new.lowerBound, orAfterOn: .new))
    let end = min(
      pairs.firstIndex(at: old.upperBound, orAfterOn: .old),
      pairs.firstIndex(at: new.upperBound, orAfterOn: .new))
    return max(0, end - first)
  }

  private static func blocks(in hunk: LineHunk, _ pairs: [LinePair]) -> [Block] {
    var blocks: [Block] = []
    var (old, new) = (hunk.oldLines.lowerBound, hunk.newLines.lowerBound)
    func appendRemainder(old oldEnd: Int, new newEnd: Int) {
      guard old < oldEnd || new < newEnd else { return }
      blocks.append(.remainder(LineHunk(old: old..<oldEnd, new: new..<newEnd)))
    }
    var index = pairs.firstIndex(at: old, orAfterOn: .old)
    while index < pairs.count, hunk.oldLines.contains(pairs[index].old) {
      let first = pairs[index]
      var count = 1
      while index + count < pairs.count, hunk.oldLines.contains(pairs[index + count].old),
        pairs[index + count] == LinePair(old: first.old + count, new: first.new + count)
      { count += 1 }
      appendRemainder(old: first.old, new: first.new)
      (old, new) = (first.old + count, first.new + count)
      blocks.append(.pairs(old: first.old..<old, new: first.new..<new))
      index += count
    }
    appendRemainder(old: hunk.oldLines.upperBound, new: hunk.newLines.upperBound)
    return blocks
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
