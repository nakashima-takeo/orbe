struct RecentMemo<Key: Hashable, Value> {
  private var recent: [Key: Value] = [:]
  private var older: [Key: Value] = [:]
  private let limit: Int

  init(limit: Int) {
    self.limit = limit
  }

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
