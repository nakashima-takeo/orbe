import Foundation

extension HarnessHub {
  func contextUsage(forSession id: String) -> HarnessContextUsage? {
    sessionById[id]?.contextUsage
  }

  func onSessionContextUsageChanged(_ session: HarnessSession) {
    guard !closing else { return }
    notify(.contextUsageChanged(sessionId: session.id, usage: session.contextUsage))
  }

  func onSessionUsageSignal(_ signal: HarnessUsageSignal) {
    guard !closing else { return }
    onUsageSignal?(signal)
  }

  func onSessionQuotaExceededSignal(
    _ signal: HarnessUsageSignal
  ) -> HarnessUsageStore.RuntimeQuotaRecordOutcome? {
    guard !closing else { return nil }
    if let handler = usageSignalWithOutcome { return handler(signal) }
    onUsageSignal?(signal)
    return nil
  }

  func emitTurnEndedUsageSignal(_ session: HarnessSession, result: HarnessTurnResult) {
    switch result {
    case .completed:
      onUsageSignal?(
        .turnCompleted(
          kind: session.kind, isRoot: session.isRoot,
          agyAdapterCommand: session.kind == .agy ? session.connection?.adapterCommand : nil))
    case .failed, .cancelled:
      break
    }
  }

  func verifyAgyQuotaExhaustion(
    forModel modelId: String?, usage: HarnessAgyUsageCommand
  ) async -> HarnessAgyExhaustionVerification {
    guard !closing, let verify = agyQuotaVerifier else { return .inconclusive }
    return await verify(modelId, usage)
  }

  func emitRootQuotaConnectedSignalIfSupported() {
    let root = rootSession
    guard !closing, root.process == .ready, let conn = root.connection, conn.info.supportsQuota
    else { return }
    onUsageSignal?(.quotaCapableSessionConnected(kind: root.kind))
  }

  func quotaCapableConnection(for kind: HarnessAgentKind) -> HarnessACPConnection? {
    guard !closing else { return nil }
    for session in sessionList where session.kind == kind && session.process == .ready {
      guard let conn = session.connection, conn.info.supportsQuota, !conn.hasExited else {
        continue
      }
      return conn
    }
    return nil
  }
}
