/// 最近使った値の覚え。鍵ごとに値を覚え、覚えた数が `limit` に達したら、それまでの覚えを古い世代に回し、その前の古い世代を
/// 手放す。古い世代の値は、使われたときに今の世代へ移る——覚える数は `limit` の 2 倍までで、使い続けている値は作り直さない。
struct RecentMemo<Key: Hashable, Value> {
  private var recent: [Key: Value] = [:]
  private var older: [Key: Value] = [:]
  private let limit: Int

  init(limit: Int) {
    self.limit = limit
  }

  /// 鍵 `key` の値（覚えに無ければ `make` で作って覚える）。
  mutating func value(for key: Key, make: () -> Value) -> Value {
    if let value = recent[key] { return value }
    let value = older[key] ?? make()
    if recent.count >= limit {
      older = recent
      recent.removeAll(keepingCapacity: true)
    }
    recent[key] = value
    return value
  }
}
