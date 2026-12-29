public struct LineComparison: Equatable, Sendable {
  public let hunks: [LineHunk]
  public let pairs: LinePairs

  public init(hunks: [LineHunk] = [], pairs: LinePairs = LinePairs()) {
    self.hunks = hunks
    self.pairs = pairs
  }

  public enum Purpose: Sendable {
    case marks
    case diff

    var limit: LineDiff.Limit {
      switch self {
      case .marks: LineDiff.gutter
      case .diff: LineDiff.diff
      }
    }
  }

  public init(base: String, current: TextRope, for purpose: Purpose) {
    self.init(LineDiff.compared(base: base, current: current, limit: purpose.limit), purpose)
  }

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

extension LineComparison {
  func tracked(through edits: some Collection<VersionedEdit>) -> LineComparison {
    guard !edits.isEmpty else { return self }
    let moved = VersionedEdit.track(hunks, through: edits)
    var pairs = pairs
    pairs.track(through: edits.lazy.map(\.span), adding: moved.entered)
    return LineComparison(hunks: moved.hunks, pairs: pairs)
  }
}

public typealias LinePairs = RowRanges<LinePair, CharacterChange>

extension LinePairs {
  public func carried(through hunks: [LineHunk]) -> LinePairs {
    var result = LinePairs()
    var next = hunks[...]
    var shift = 0
    for entry in entries {
      while let hunk = next.first, hunk.oldLines.upperBound <= entry.row.new {
        shift = hunk.newLines.upperBound - hunk.oldLines.upperBound
        next.removeFirst()
      }
      if let hunk = next.first, hunk.oldLines.contains(entry.row.new) { continue }
      result.append(
        LinePair(old: entry.row.old, new: entry.row.new + shift), spans[entry.spans])
    }
    return result
  }
}

public struct LinePair: RangedRow {
  public enum Side: Sendable {
    case old
    case new
  }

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

  public mutating func extend(through last: CharacterChange) {
    old = old.lowerBound..<last.old.upperBound
    new = new.lowerBound..<last.new.upperBound
  }
}
