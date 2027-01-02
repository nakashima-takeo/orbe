import Foundation

extension HarnessSession {
  func quotaExceededSignal(
    _ detail: HarnessTurnQuotaExceeded, agyAdapter: HarnessAdapterCommand?
  ) -> HarnessUsageSignal {
    let hints =
      kind == .claude
      ? currentModelChoice.flatMap {
        $0.options.isEmpty ? nil : HarnessQuotaModelHints(claudeChoice: $0)
      }
      : nil
    return .quotaExceeded(
      kind: kind, model: currentModel, sessionModelHints: hints, detail: detail,
      agyAdapterCommand: agyAdapter)
  }

  static func quotaExceededFailure(from error: Error) -> HarnessTurnFailure? {
    guard case HarnessACPError.rpcError(_, let code, _, let data) = error,
      code == HarnessACPError.quotaExceededCode
    else { return nil }
    let detail = HarnessACPDecode.quotaExceededData(from: data)
    return HarnessTurnFailure(
      message: describeError(error),
      kind: .quotaExceeded(
        HarnessTurnQuotaExceeded(
          poolId: detail.poolId, meterId: detail.meterId, resetsAt: detail.resetsAt,
          rateLimit: detail.rateLimit, source: .acpError)))
  }

  static func agyQuotaExceededFailure(
    _ verification: HarnessAgyExhaustionVerification
  ) -> HarnessTurnFailure? {
    guard case .exhausted(let quota, let summary) = verification else { return nil }
    return HarnessTurnFailure(
      message: HarnessMessages.agyQuotaExceededError,
      kind: .quotaExceeded(
        HarnessTurnQuotaExceeded(
          poolId: summary.exhaustedPools.first?.id, meterId: nil, resetsAt: summary.recoveryAt,
          rateLimit: nil, source: .agyWarningVerified(quota))))
  }

  func verifyAgyQuotaWarningIfNeeded(
    stopReason: HarnessACPStopReason,
    turnState: HarnessTurnState,
    token: UInt64
  ) async -> HarnessAgyExhaustionVerification? {
    guard kind == .agy, stopReason == .endTurn, turnState.agyQuotaWarningDetected,
      turnState.cancelled == nil, turnState.forcedFailureReason == nil,
      !turnState.isHandingOff, let host, let usage = connection?.agyUsage
    else { return nil }
    let model = currentModel
    let task = Task { @MainActor [weak host] in
      await host?.verifyAgyQuotaExhaustion(forModel: model, usage: usage) ?? .inconclusive
    }
    agyVerifyTask = task
    defer { agyVerifyTask = nil }
    let verification = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    guard !host.isClosing, isActiveConnection(token: token), turnState.cancelled == nil,
      turnState.forcedFailureReason == nil
    else { return nil }
    return verification
  }

  func trackAgyQuotaWarning(_ chunk: String) {
    guard kind == .agy, let turnState = turn, !turnState.agyQuotaWarningDetected else { return }
    let window = turnState.agyTrailingChars + chunk
    if window.range(of: "\n⚠ ") != nil {
      turnState.agyQuotaWarningDetected = true
    }
    turnState.agyTrailingChars = String(window.suffix(2))
  }

  func trimAgyQuotaWarning() {
    emitEffect(transcript.trimActiveAgyQuotaWarning())
  }
}
