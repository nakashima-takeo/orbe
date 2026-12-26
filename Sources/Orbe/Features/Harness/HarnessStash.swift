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

  nonisolated init() {}

  func item(seq: Int) -> HarnessStashItem? {
    items.first { $0.seq == seq }
  }

  @discardableResult
  func add(_ text: String) -> HarnessStashItem? {
    guard let text = Self.storable(text) else { return nil }
    lastSeq += 1
    let item = HarnessStashItem(seq: lastSeq, text: text)
    items.insert(item, at: 0)
    onChange?(items)
    return item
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

  func move(to other: HarnessStash, except seq: Int?) {
    let moved = items.filter { $0.seq != seq }
    guard !moved.isEmpty else { return }
    other.items = moved
    other.lastSeq = lastSeq
    other.onChange?(moved)
    items.removeAll { $0.seq != seq }
    onChange?(items)
  }

  func load(_ saved: [HarnessStashItem]) {
    items = saved
    lastSeq = saved.first?.seq ?? 0
  }

  private static func storable(_ text: String) -> String? {
    let text = text.replacingOccurrences(of: "\0", with: "", options: .literal)
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
  }
}
