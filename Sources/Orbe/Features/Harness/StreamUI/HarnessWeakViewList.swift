import AppKit

struct WeakViewList<V: NSView> {
  private struct Entry {
    weak var view: V?
  }

  private var entries: [Entry] = []

  var isEmpty: Bool {
    entries.allSatisfy { $0.view == nil }
  }

  @discardableResult
  mutating func register(_ view: V) -> Bool {
    pruneDead()
    guard !entries.contains(where: { $0.view === view }) else { return false }
    entries.append(Entry(view: view))
    return true
  }

  @discardableResult
  mutating func unregister(_ view: V) -> Bool {
    pruneDead()
    let before = entries.count
    entries.removeAll { $0.view === view }
    return entries.count != before
  }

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
