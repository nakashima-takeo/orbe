/// 2 つの本文の行の比べの結果——変わった行の区間と、区間の中で書き換え前の行と後の行を結んだ対。対は両側とも昇順で
/// 交わらず、両端は同じ区間に入る。
public struct LineComparison: Equatable, Sendable {
  public let hunks: [LineHunk]
  public let pairs: LinePairs

  public init(hunks: [LineHunk] = [], pairs: LinePairs = LinePairs()) {
    self.hunks = hunks
    self.pairs = pairs
  }

  /// 何のために比べるか。手間の上限と、対まで求めるかが決まる。
  public enum Purpose: Sendable {
    /// 行の印（git ガター）。区間だけを求める。
    case marks
    /// diff。対まで求める。
    case diff

    var limit: LineDiff.Limit {
      switch self {
      case .marks: LineDiff.gutter
      case .diff: LineDiff.diff
      }
    }
  }

  /// 底の本文 `base` と写し `current` を比べる。
  public init(base: String, current: TextRope, for purpose: Purpose) {
    self.init(LineDiff.compared(base: base, current: current, limit: purpose.limit), purpose)
  }

  /// 2 つの写しを比べる（`old` が底）。
  public init(old: TextRope, new: TextRope, for purpose: Purpose) {
    self.init(LineDiff.compared(old: old, new: new, limit: purpose.limit), purpose)
  }

  private init(_ compared: LineDiff.Compared, _ purpose: Purpose) {
    guard purpose == .diff, let lines = compared.lines else {
      self.init(hunks: compared.hunks)
      return
    }
    self.init(
      hunks: compared.hunks,
      pairs: LinePairing.pairs(compared.hunks, old: lines.old, new: lines.new))
  }
}

/// 行の対ごとの、変わった字の範囲。字の違いが画面に出ない対（行末の `\r` だけが違う行）は、範囲を持たない。
public typealias LinePairs = RowRanges<LinePair, CharacterChange>

/// 書き換え前の行と後の行の対（0 始まり）。
public struct LinePair: RangedRow {
  public let old: Int
  public var new: Int

  public init(old: Int, new: Int) {
    self.old = old
    self.new = new
  }

  public var line: Int {
    get { new }
    set { new = newValue }
  }
}

/// 対の両側の、変わった字の範囲（行の中の桁）。片方だけに在る変更は、もう片方が、変更の入る桁の空の範囲になる。
public struct CharacterChange: ColumnSpan {
  public var old: Range<Int>
  public var new: Range<Int>

  public init(old: Range<Int>, new: Range<Int>) {
    self.old = old
    self.new = new
  }

  public var columns: Range<Int> {
    get { new }
    set { new = newValue }
  }
}
