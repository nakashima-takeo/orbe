extension HarnessTabBody {
  var acceptsInstruction: Bool {
    guard !isConnecting, !isUsedByJob else { return false }
    return switch binding {
    case .dormant, .saved, .failed: true
    case .live: projectedStatus?.state == "idle" || projectedStatus?.state == "done"
    case .fresh, .awaitingJob, .unavailable: false
    }
  }

  // 巻き戻しを確定している間は、どの発言の次に続くかが決まっていない。
  var queuesInstruction: Bool { !isUsedByJob && rewind?.submission == nil }

  private var isUsedByJob: Bool { isHeldByJob || isUsedByJobRun() }
}
