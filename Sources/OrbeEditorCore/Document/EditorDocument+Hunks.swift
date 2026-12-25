extension EditorDocument {
  public enum HunksChange: Sendable {
    case changed
    case arrived
  }

  public var comparison: LineComparison { comparing.result }
  public var hunks: [LineHunk] { comparing.result.hunks }
  public func hunksBase(for purpose: LineComparison.Purpose) -> String? {
    purpose == .diff && comparing.purpose == .marks ? nil : comparing.base
  }
  public var hunksAreCurrent: Bool { comparing.pending == nil }

  public func carriedToText(_ pairs: LinePairs) -> LinePairs {
    guard let settled = comparing.settled, let edits = edits(since: settled.version) else {
      return LinePairs()
    }
    var carried = pairs.carried(through: settled.hunks)
    carried.track(through: edits.lazy.map(\.span))
    return carried
  }
}

struct ComparisonReception {
  private(set) var result = LineComparison()
  private(set) var base: String?
  private(set) var purpose = LineComparison.Purpose.marks
  private(set) var settled: (hunks: [LineHunk], version: Int)?
  private(set) var generation = 0
  private(set) var pending: Int?
  private var firstRequest: Int?

  var recordsSince: Int? { settled?.version ?? firstRequest }

  mutating func restart() { generation += 1 }

  mutating func request(at version: Int) {
    pending = version
    if firstRequest == nil { firstRequest = version }
  }

  mutating func settle(
    _ outcome: HunksOutcome, base: String?, purpose: LineComparison.Purpose,
    edits: ArraySlice<VersionedEdit>
  ) -> Bool {
    if pending == outcome.version { pending = nil }
    settled = (outcome.comparison.hunks, outcome.version)
    return place(outcome.comparison.tracked(through: edits), base: base, purpose: purpose)
  }

  mutating func track(through edits: [VersionedEdit]) -> Bool {
    place(result.tracked(through: edits), base: base, purpose: purpose)
  }

  mutating func clear() -> Bool {
    (settled, pending, firstRequest) = (nil, nil, nil)
    return place(LineComparison(), base: nil, purpose: .marks)
  }

  private mutating func place(
    _ next: LineComparison, base nextBase: String?, purpose nextPurpose: LineComparison.Purpose
  ) -> Bool {
    let changes =
      next.hunks != result.hunks || !utf8Equal(nextBase, base) || nextPurpose != purpose
    (result, base, purpose) = (next, nextBase, nextPurpose)
    return changes
  }
}
