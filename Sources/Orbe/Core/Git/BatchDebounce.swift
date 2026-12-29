import Foundation

struct BatchDebounce {
  static let debounce: TimeInterval = 0.2
  static let maximumDelay: TimeInterval = 1.0

  private struct Window {
    let first: Date
    var last: Date
    var due: Date {
      min(
        last.addingTimeInterval(BatchDebounce.debounce),
        first.addingTimeInterval(BatchDebounce.maximumDelay))
    }
  }

  private var pending = RepoWatcher.Batch()
  private var window: Window?

  var dueDate: Date? { window?.due }

  mutating func note(_ batch: RepoWatcher.Batch, at now: Date) -> Date {
    pending.merge(batch)
    var window = self.window ?? Window(first: now, last: now)
    window.last = now
    self.window = window
    return window.due
  }

  mutating func flush(at now: Date) -> RepoWatcher.Batch? {
    guard let window, now >= window.due else { return nil }
    defer {
      pending = RepoWatcher.Batch()
      self.window = nil
    }
    return pending
  }
}
