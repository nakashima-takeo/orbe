import Foundation

struct InstructionDraft: Equatable {
  private struct Attempt: Equatable {
    let id: UUID
    let since: Date?
    let isQueued: Bool
  }

  var text = "" {
    didSet { if text != oldValue { attempt = nil } }
  }
  private var attempt: Attempt?

  var instruction: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var isQueued: Bool { attempt?.isQueued == true }

  // Mac は、タブの状態が変わった後も、同じ ID の予約を 2 回は受け付けない。
  mutating func attempt(since: Date? = nil, isQueued: Bool = false) -> UUID {
    if let attempt, attempt.isQueued == isQueued, isQueued || attempt.since == since {
      return attempt.id
    }
    let id = UUID()
    attempt = Attempt(id: id, since: since, isQueued: isQueued)
    return id
  }

  mutating func endAttempt() { attempt = nil }
}
