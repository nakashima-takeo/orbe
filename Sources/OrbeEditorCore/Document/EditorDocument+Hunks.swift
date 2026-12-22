/// 底の本文（`baseline`）との比べ——行の区間と、対の変わった字の範囲。
extension EditorDocument {
  /// 比べの結果の知らせの種類（→ `onHunksChange`）。
  public enum HunksChange: Sendable {
    /// 区間か、その底の値か、求めた目的が変わった。
    case changed
    /// 裏の結果が届き、区間も底も目的も同じだった（打ち続けている間に届く、前の版の結果も含む）。対と字の範囲だけは違いうる。
    case arrived
  }

  /// baseline と本文の行の比べ（区間の形は `LineDiff` の出力と同じ）。編集の直後は前の結果を編集でずらしたもの（同じ形だが
  /// 最小とは限らず、行の数を変えない編集の後は区間の外の行の中身が底と違いうる——`LineComparison.tracked`）で、裏の結果が
  /// 届くと置き換わる。
  public var comparison: LineComparison { comparing.result }
  /// 比べの区間。
  public var hunks: [LineHunk] { comparing.result.hunks }
  /// 目的 `purpose` に使える比べの底（使える結果がまだ無いか、baseline が無ければ nil）。比べと組で変わる——baseline を置き
  /// 直してから結果が届くまでは、前の baseline とそれに対する比べ（その後の編集でずらしたもの）の組のまま。この組と今の本文は、
  /// いつでも互いに食い違わない。行の印のための結果は対を持たないので、diff には使えない。
  public func hunksBase(for purpose: LineComparison.Purpose) -> String? {
    purpose == .diff && comparing.purpose == .marks ? nil : comparing.base
  }
  /// 比べが今の版・今の baseline・今の目的に対する裏の結果か（編集でずらしただけ・頼み直した結果を待っている間は
  /// false。baseline が無ければ true）。
  public var hunksAreCurrent: Bool { comparing.pending == nil }

  /// 新しい側が底（`hunksBase(for:)`）の行である対（底を新しい側に持つ別の比べの結果）を、今の本文の行へ移す。変わっていない底の行は
  /// 本文の 1 行と同じ中身なので、最後に置いた裏の結果の区間で本文の行へ移し、その結果の版より後の編集でずらす。変わった行の
  /// 対は外す。
  public func carriedToText(_ pairs: LinePairs) -> LinePairs {
    guard let settled = comparing.settled, let edits = edits(since: settled.version) else {
      return LinePairs()
    }
    var carried = pairs.carried(through: settled.hunks)
    carried.track(through: edits.lazy.map(\.span))
    return carried
  }
}

/// 底の本文との比べの依頼と、受け取った結果。文書（`EditorDocument`）が持つ。
struct ComparisonReception {
  /// 今の本文に対する結果と、その底と、求めた目的。
  private(set) var result = LineComparison()
  private(set) var base: String?
  private(set) var purpose = LineComparison.Purpose.marks
  /// 最後に置いた裏の結果の、届いたままの区間と版（まだ無ければ nil）。
  private(set) var settled: (hunks: [LineHunk], version: Int)?
  /// 依頼を置き直す（baseline か目的が変わる）たびに進む番号。前の番号の結果は届いても置かない。
  private(set) var generation = 0
  /// 頼んで、まだその結果を受け取っていない版（最後に頼んだ版）。
  private(set) var pending: Int?
  /// 結果をまだ 1 つも置いていない間の、最初に頼んだ版。
  private var firstRequest: Int?

  /// 編集の記録を残す起点の版（baseline が無ければ nil）——置いている結果の版。まだ結果を置いていなければ、最初に頼んだ版。
  /// これより後ろの版の結果が届きうるので記録が要り、底の行を今の本文の行へ移すのにも要る。この版は次の結果が届くまで
  /// 動かないので、裏の行差分 1 回が打鍵の間隔より長くても、打ち続けている間に届く古い版の結果を今の版へ写して置ける。
  var recordsSince: Int? { settled?.version ?? firstRequest }

  mutating func restart() { generation += 1 }

  mutating func request(at version: Int) {
    pending = version
    if firstRequest == nil { firstRequest = version }
  }

  /// 裏の結果を、その版より後の編集 `edits` で今の版へ写して置く。区間か底の値か目的が変わったら true。
  mutating func settle(
    _ outcome: HunksOutcome, base: String?, purpose: LineComparison.Purpose,
    edits: ArraySlice<VersionedEdit>
  ) -> Bool {
    if pending == outcome.version { pending = nil }
    settled = (outcome.comparison.hunks, outcome.version)
    return place(outcome.comparison.tracked(through: edits), base: base, purpose: purpose)
  }

  /// 編集で結果をずらす。区間が変わったら true。
  mutating func track(through edits: [VersionedEdit]) -> Bool {
    place(result.tracked(through: edits), base: base, purpose: purpose)
  }

  /// baseline が無くなった。結果を空にする。値が変わったら true。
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
