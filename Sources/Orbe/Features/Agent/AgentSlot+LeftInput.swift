extension AgentSlot {
  mutating func setLeftInput(_ hasLeftInput: Bool) {
    guard case .live(let session, var report?) = self, report.turn == nil else { return }
    report.hasLeftInput = hasLeftInput
    self = .live(session: session, report: report)
  }
}
