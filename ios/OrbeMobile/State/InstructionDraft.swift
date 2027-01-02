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

  // 待っていたターンが完了するだけで、タブの状態は変わる。そこで予約の ID を替えると、受け付けられていた指示がもう一度送られる。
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
