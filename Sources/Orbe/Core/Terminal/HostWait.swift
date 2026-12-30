import Foundation

struct HostWait {
  static let noticeDelay = DispatchTimeInterval.seconds(1)

  var wasCut = false
  var requestedAt: DispatchTime?
  private var startedAt: DispatchTime?
  private var numberRefusedAt: DispatchTime?

  var status: TerminalStatus {
    guard isOverdue(startedAt, Self.noticeDelay) else { return .available }
    return wasCut ? .disconnected : .preparing
  }

  func isUnanswered(after limit: DispatchTimeInterval) -> Bool { isOverdue(requestedAt, limit) }

  mutating func isNumberInUse(beyond limit: DispatchTimeInterval) -> Bool {
    numberRefusedAt = numberRefusedAt ?? .now()
    return isOverdue(numberRefusedAt, limit)
  }

  mutating func hostWasReplaced() { numberRefusedAt = nil }

  mutating func begin() -> Bool {
    guard startedAt == nil else { return false }
    startedAt = .now()
    return true
  }

  private func isOverdue(_ start: DispatchTime?, _ limit: DispatchTimeInterval) -> Bool {
    start.map { .now() >= $0 + limit } ?? false
  }
}
