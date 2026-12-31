import Foundation

struct InstructionDraft: Equatable {
  private struct Attempt: Equatable {
    let id: UUID
    let since: Date?
  }

  var text = "" {
    didSet { if text != oldValue { attempt = nil } }
  }
  var agent: StartOption.ID? {
    didSet { if agent != oldValue { attempt = nil } }
  }
  private var attempt: Attempt?

  var instruction: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  mutating func attempt(since: Date? = nil) -> UUID {
    if let attempt, attempt.since == since { return attempt.id }
    let id = UUID()
    attempt = Attempt(id: id, since: since)
    return id
  }

  mutating func endAttempt() { attempt = nil }
}

struct Revision: Equatable {
  let choice: Choice
  var text = ""

  var instruction: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
