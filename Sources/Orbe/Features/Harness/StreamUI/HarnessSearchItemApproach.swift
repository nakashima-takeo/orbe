/// 画面に出ていない表示項目への近づき方。
///
/// `LazyVStack` は画面外の項目の高さを見積もるので、`scrollTo` は目的の項目より手前や先に着き、呼び直しても同じ位置に留まる
/// ことがある。近づく間は `scrollTo` で一気に寄り、近づかなくなったら、位置を実測できる「出ている項目」の端から隣の項目へ順に進む。
struct HarnessSearchItemApproach {
  /// 出ている項目から目的の項目までの隔たり。
  enum Distance: Equatable {
    case shown
    case items(Int, HarnessTurnDirection)
    /// 項目が 1 つも出ていない。
    case unknown
  }

  enum Step: Equatable {
    /// `scrollTo` で目的の項目へ移る。
    case jump
    /// 出ている項目の隣へ進む。
    case neighbor(HarnessTurnDirection)
    /// 会話の先頭の側へ戻る。見積もりが大きすぎて会話の終わりより先に着いても、先頭の側には必ず項目がある。
    case backtrack(pages: Int)
  }

  private var hasJumped = false
  private var usesNeighbor = false
  /// 今の近づき方で、最も近づいたときの項目数。
  private var nearestCount: Int?
  private var backtrackPages = 1

  /// 次の移動と、これまでより目的の項目に近づいたか。行き来を繰り返す間は、近づいたとみなさない。
  mutating func next(distance: Distance) -> (step: Step, isCloser: Bool) {
    defer { hasJumped = true }
    switch distance {
    case .unknown where hasJumped:
      defer { backtrackPages *= 2 }
      return (.backtrack(pages: backtrackPages), false)
    case .shown, .unknown:
      return (.jump, false)
    case .items(let count, let direction):
      backtrackPages = 1
      let isCloser = nearestCount.map { count < $0 } ?? true
      if isCloser {
        nearestCount = count
      } else if !usesNeighbor {
        usesNeighbor = true
        nearestCount = count
      }
      return (usesNeighbor ? .neighbor(direction) : .jump, isCloser)
    }
  }
}
