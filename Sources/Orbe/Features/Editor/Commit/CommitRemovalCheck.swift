/// 本体に出ているコミットが一覧（Changes のグラフのページング窓・PR の取得上限）から外れたとき、押し出されただけか
/// 履歴（PR はその範囲）から消えたかを git に問う確認の記録。同じ組（一覧とコミット）には 1 度だけ問い、組が替わるか
/// 確認をやめれば、届く前の答えを捨てる。
struct CommitRemovalCheck<Key: Equatable> {
  private var key: Key?
  private var generation = 0

  /// 組 `key` の確認を始める。始めたらその確認の印を返し、同じ組を確認済み・確認中なら nil を返す。
  mutating func begin(_ key: Key) -> Int? {
    guard self.key != key else { return nil }
    self.key = key
    generation &+= 1
    return generation
  }

  /// 印 `token` の確認の答えを、まだ当ててよいか。
  func isCurrent(_ token: Int) -> Bool { generation == token }

  /// 確認をやめる（走っている確認の答えは捨てる）。
  mutating func clear() {
    guard key != nil else { return }
    key = nil
    generation &+= 1
  }
}

/// Changes のグラフで確認する組——読んだグラフ・HEAD のコミットと、グラフに無かった本体のコミット。
struct GraphCommitRemovalKey: Equatable {
  let graph: GitCommitGraph
  let head: String?
  let oid: String
}

/// PR のコミットで確認する組——PR の状態・diff の両端と、PR の中身に無かった本体のコミット。
struct PullRequestCommitRemovalKey: Equatable {
  let state: ObjectIdentifier
  let ends: PullRequestState.DiffEnds
  let oid: String
}
