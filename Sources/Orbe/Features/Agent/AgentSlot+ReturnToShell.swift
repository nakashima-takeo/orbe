import Foundation

extension AgentSlot {
  mutating func setReturnedToShell(at date: Date?) {
    guard case .live(let session, var report?) = self else { return }
    report.returnedToShellAt = date
    self = .live(session: session, report: report)
  }
}
