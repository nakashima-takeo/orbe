import Foundation

/// 上限付き挿入順キャッシュ。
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
    setValue(created, for: key)
    return created
  }

  /// 既存のキーは値だけを替え、挿入順を変えない。
  mutating func setValue(_ value: Value, for key: Key) {
    if storage[key] == nil {
      if storage.count >= limit, !order.isEmpty {
        let oldest = order.removeFirst()
        storage.removeValue(forKey: oldest)
      }
      order.append(key)
    }
    storage[key] = value
  }
}
