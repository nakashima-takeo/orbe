import Foundation
import Observation

/// Stash の 1 件。`seq` が大きいほど新しい。
struct HarnessStashItem: Equatable, Sendable, Identifiable {
  let seq: Int
  var text: String

  var id: Int { seq }
}

/// 会話に属する、送信前の文の控え。人が送る時を決めるため、エンジンが自動で配る予約入力とは持ち主を分ける。
@MainActor
@Observable
final class HarnessStash {
  /// `seq` の降順（新しいものが先頭）。
  private(set) var items: [HarnessStashItem] = []
  /// 最後に付けた `seq`。取り除いた項目の `seq` を別の項目が引き継がないよう、一覧とは別に持つ。
  @ObservationIgnored private var lastSeq = 0
  @ObservationIgnored var onChange: (([HarnessStashItem]) -> Void)?

  nonisolated init() {}

  func item(seq: Int) -> HarnessStashItem? {
    items.first { $0.seq == seq }
  }

  /// 空白だけの本文は加えず `nil` を返す。
  @discardableResult
  func add(_ text: String) -> HarnessStashItem? {
    guard let text = Self.storable(text) else { return nil }
    lastSeq += 1
    let item = HarnessStashItem(seq: lastSeq, text: text)
    items.insert(item, at: 0)
    onChange?(items)
    return item
  }

  /// 空白だけの本文では書き換えない。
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

  /// `seq` の項目だけを残し、ほかを空の `other` へ同じ並びで移す。
  func move(to other: HarnessStash, except seq: Int?) {
    let moved = items.filter { $0.seq != seq }
    guard !moved.isEmpty else { return }
    other.items = moved
    other.lastSeq = lastSeq
    other.onChange?(moved)
    items.removeAll { $0.seq != seq }
    onChange?(items)
  }

  /// 保存済みの一覧で始める。
  func load(_ saved: [HarnessStashItem]) {
    items = saved
    lastSeq = saved.first?.seq ?? 0
  }

  /// SQLite の `length()` は U+0000 を文字列の終端とみなし、先頭にあると本文が非空の制約に反するため、
  /// U+0000 を除く。
  private static func storable(_ text: String) -> String? {
    let text = text.replacingOccurrences(of: "\0", with: "")
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
  }
}
