import AppKit

/// `NSViewRepresentable` の新旧ビュー交差でも新ビュー参照を失わないための弱参照リスト。
struct WeakViewList<V: NSView> {
  private struct Entry {
    weak var view: V?
  }

  private var entries: [Entry] = []

  var isEmpty: Bool {
    entries.allSatisfy { $0.view == nil }
  }

  /// 死参照を除き、未登録時のみ末尾へ追加する。
  @discardableResult
  mutating func register(_ view: V) -> Bool {
    pruneDead()
    guard !entries.contains(where: { $0.view === view }) else { return false }
    entries.append(Entry(view: view))
    return true
  }

  /// 死参照を除き、`===` 一致要素のみを削除する。
  @discardableResult
  mutating func unregister(_ view: V) -> Bool {
    pruneDead()
    let before = entries.count
    entries.removeAll { $0.view === view }
    return entries.count != before
  }

  /// ウィンドウ所属済みの最新生存要素を優先し、無ければ最新生存要素を返す。
  var preferred: V? {
    if let mounted = entries.last(where: { $0.view?.window != nil })?.view {
      return mounted
    }
    return entries.last(where: { $0.view != nil })?.view
  }

  func contains(_ responder: NSResponder) -> Bool {
    entries.contains { $0.view === responder }
  }

  private mutating func pruneDead() {
    entries.removeAll { $0.view == nil }
  }
}
