import Foundation
import Observation

struct HarnessStashItem: Equatable, Sendable, Identifiable {
  let seq: Int
  var text: String

  var id: Int { seq }
}

@MainActor
@Observable
final class HarnessStash {
  private(set) var items: [HarnessStashItem] = []
  @ObservationIgnored private var lastSeq = 0
  @ObservationIgnored var onChange: (([HarnessStashItem]) -> Void)?
  @ObservationIgnored var moveFromComposer: (([HarnessStashItem]) -> Bool)?

  nonisolated init() {}

  func item(seq: Int) -> HarnessStashItem? {
    items.first { $0.seq == seq }
  }

  @discardableResult
  func add(_ text: String, fromComposer: Bool = false) -> HarnessStashItem? {
    guard lastSeq < Int.max, let text = Self.storable(text) else { return nil }
    let item = HarnessStashItem(seq: lastSeq + 1, text: text)
    if fromComposer, let moveFromComposer, !moveFromComposer([item] + items) { return nil }
    lastSeq = item.seq
    items.insert(item, at: 0)
    if !fromComposer { onChange?(items) }
    return item
  }

  func add(undelivered deliveries: [HarnessDelivery]) {
    for delivery in deliveries.reversed() { add(delivery.shown) }
  }

  func update(seq: Int, text: String) {
    guard let text = Self.storable(text),
      let index = items.firstIndex(where: { $0.seq == seq }), items[index].text != text
    else { return }
    items[index].text = text
    onChange?(items)
  }

  func remove(seq: Int) {
    guard let index = items.firstIndex(where: { $0.seq == seq }) else { return }
    items.remove(at: index)
    onChange?(items)
  }

  func transfer(to other: HarnessStash, except seq: Int?) {
    other.items = items.filter { $0.seq != seq }
    other.lastSeq = lastSeq
    items.removeAll { $0.seq != seq }
  }

  func load(_ saved: [HarnessStashItem]) {
    items = saved
    lastSeq = saved.first?.seq ?? 0
  }

  func restoreKeepingAdditions(_ saved: [HarnessStashItem]) -> Bool {
    let previousSeq = saved.first?.seq ?? 0
    guard items.count <= Int.max - previousSeq else { return false }
    let newestSeq = previousSeq + items.count
    let additions = items.enumerated().map { offset, item in
      HarnessStashItem(seq: newestSeq - offset, text: item.text)
    }
    load(additions + saved)
    return true
  }

  private static func storable(_ text: String) -> String? {
    let text = text.replacingLiteral("\0", with: "")
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
  }
}
