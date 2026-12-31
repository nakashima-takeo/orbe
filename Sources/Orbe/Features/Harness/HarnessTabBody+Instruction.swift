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
