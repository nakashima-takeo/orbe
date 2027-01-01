import Foundation

extension HarnessACPConnection {
  var agyUsage: HarnessAgyUsageCommand? { HarnessAgyUsageCommand(adapterCommand: adapterCommand) }

  var latestQuotaStatus: HarnessACPQuotaStatus? {
    ioQueue.sync { lastQuotaStatus }
  }

  func initialQuotaSignals(for kind: HarnessAgentKind, committing: Bool) -> [HarnessUsageSignal] {
    ioQueue.sync {
      defer { if committing { initialRateLimits = nil } }
      var signals: [HarnessUsageSignal] = []
      if let lastQuotaStatus {
        signals.append(
          .quotaStatusUpdated(
            kind: kind, status: lastQuotaStatus,
            agyAdapterCommand: kind == .agy ? adapterCommand : nil))
      }
      if kind == .claude, let initialRateLimits {
        signals += initialRateLimits.keys.sorted().compactMap { initialRateLimits[$0] }
          .map(HarnessUsageSignal.claudeRateLimitReceived)
      }
      return signals
    }
  }

  func fetchQuotaStatus() async throws -> HarnessACPQuotaStatus {
    let result = try await sendCancellableRequest(method: "quota/status", params: [:])
    guard let decoded = HarnessACPDecode.quotaStatus(result) else {
      throw HarnessACPError.invalidResponse(method: "quota/status", detail: "pools が配列ではありません")
    }
    ioQueue.async { [self] in
      lastQuotaStatus = decoded
      initialRateLimits?.removeAll()
    }
    return decoded
  }
}
