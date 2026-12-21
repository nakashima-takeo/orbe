import Foundation

/// 上限付き挿入順キャッシュ（確定 Markdown・確定 diff 専用）。
struct HarnessBoundedCache<Key: Hashable, Value> {
  private let limit: Int
  private var storage: [Key: Value] = [:]
  private var order: [Key] = []

  init(limit: Int) {
    self.limit = max(1, limit)
  }

  func existingValue(for key: Key) -> Value? {
    storage[key]
  }

  mutating func value(for key: Key, make: () -> Value) -> Value {
    if let cached = storage[key] { return cached }
    let created = make()
    if storage.count >= limit, !order.isEmpty {
      let oldest = order.removeFirst()
      storage.removeValue(forKey: oldest)
    }
    storage[key] = created
    order.append(key)
    return created
  }
}
