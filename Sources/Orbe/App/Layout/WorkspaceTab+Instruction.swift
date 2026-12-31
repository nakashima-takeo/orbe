extension WorkspaceTab {
  var acceptsInstruction: Bool {
    switch body {
    case .terminal(let body): body.acceptsInstruction
    case .harness(let body): body.acceptsInstruction
    }
  }
}

extension HarnessTabBody {
  var acceptsInstruction: Bool {
    guard !isConnecting, !isHeldByJob, !isUsedByJobRun() else { return false }
    return switch binding {
    case .dormant, .saved, .failed: true
    case .live: projectedStatus?.state == "idle" || projectedStatus?.state == "done"
    case .fresh, .awaitingJob, .unavailable: false
    }
  }
}
