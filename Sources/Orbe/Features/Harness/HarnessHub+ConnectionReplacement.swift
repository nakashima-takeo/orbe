import Foundation

enum HarnessConnectionReplacementFailure: Error {
  case closing
  case cancelled
  case conflicted
  case notSelected
  case aborted
  case launchFailed(Error)
}

extension HarnessHub {
  struct ConnectionReplacementSpec {
    let session: HarnessSession
    let request: HarnessSession.ConnectionReplacementRequest
    var recoveryGeneration: UInt64?
    var quotaVerifier: HarnessQuotaVerifier?
  }

  typealias ApplyReplacement =
    @MainActor (HarnessSession.CommittedReplacement, HarnessHandoffContext?) -> Void

  private struct ReplacementAttempt {
    let spec: ConnectionReplacementSpec
    let oldConn: HarnessACPConnection?
    let oldToken: UInt64
    let oldKind: HarnessAgentKind
  }

  func replaceConnection(
    _ spec: ConnectionReplacementSpec, apply: ApplyReplacement
  ) async throws(HarnessConnectionReplacementFailure) {
    let session = spec.session
    guard !closing, !session.stopped else { throw .closing }
    let attempt = ReplacementAttempt(
      spec: spec, oldConn: session.connection, oldToken: session.connectionToken,
      oldKind: session.kind)
    let task = session.beginConnectionReplacement(host: self, request: spec.request)
    setUnreadCompletion(false)
    notify(.sessionsChanged)

    let established: HarnessSession.EstablishedReplacement
    do {
      established = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
    } catch {
      session.clearConnectionReplacement()
      throw settleFailedReplacement(
        attempt, error is CancellationError ? .cancelled : .launchFailed(error))
    }
    try await verifyReplacement(attempt, established: established)
    commitReplacement(attempt, established: established, apply: apply)
  }

  private func verifyReplacement(
    _ attempt: ReplacementAttempt, established: HarnessSession.EstablishedReplacement
  ) async throws(HarnessConnectionReplacementFailure) {
    try await requireNoConflict(attempt, established: established)
    guard let quotaVerifier = attempt.spec.quotaVerifier else { return }
    let result = await quotaVerifier.verify(established.connection)
    guard result == .verified else {
      await attempt.spec.session.abandonReplacement(established)
      notify(.sessionsChanged)
      throw result == .aborted ? .aborted : .notSelected
    }
    try await requireNoConflict(attempt, established: established)
  }

  private func requireNoConflict(
    _ attempt: ReplacementAttempt, established: HarnessSession.EstablishedReplacement
  ) async throws(HarnessConnectionReplacementFailure) {
    let session = attempt.spec.session
    let isCancelled =
      Task.isCancelled || session.connectionReplacement?.isCancelledByInterrupt == true
    guard !isCancelled, canCommitReplacement(attempt, established: established) else {
      await session.abandonReplacement(established)
      throw settleFailedReplacement(attempt, isCancelled ? .cancelled : .conflicted)
    }
  }

  private func canCommitReplacement(
    _ attempt: ReplacementAttempt, established: HarnessSession.EstablishedReplacement
  ) -> Bool {
    let session = attempt.spec.session
    return session.connectionReplacement?.token == established.prepared.token
      && !closing && !session.stopped
      && session.connection === attempt.oldConn && session.connectionToken == attempt.oldToken
      && attempt.oldConn?.hasExited != true && !established.connection.hasExited
      && approvalPolicyRevision == established.prepared.approvalPolicyRevision
      && attempt.spec.quotaVerifier?.isCurrent() != false
      && attempt.spec.recoveryGeneration.map {
        session.recoveryWait?.generation == $0
      } ?? true
  }

  private func commitReplacement(
    _ attempt: ReplacementAttempt, established: HarnessSession.EstablishedReplacement,
    apply: ApplyReplacement
  ) {
    let session = attempt.spec.session
    let newConn = established.connection
    let committed = withDatabaseBatch {
      let committed = session.commitReplacement(
        newConn, replacing: attempt.oldConn, prepared: established.prepared)
      apply(committed, established.prepared.context)
      return committed
    }
    recordModelChoice(committed.choice, from: newConn.probeSource, validity: newConn.cacheValidity)
    recordOpeningEffort(of: session)
    onConnectionChanged?()
    if attempt.oldKind == .claude { onQuotaModelHintsSourceChanged?() }
    recordAvailableCommands(of: session)
    notify(.contextUsageChanged(sessionId: session.id, usage: nil))
    for signal in newConn.initialQuotaSignals(for: session.kind, committing: true) {
      onSessionUsageSignal(signal)
    }
    if newConn.info.supportsQuota {
      onUsageSignal?(.quotaCapableSessionConnected(kind: session.kind))
    }
    notify(.sessionsChanged)
    session.reconcile()
  }

  private func settleFailedReplacement(
    _ attempt: ReplacementAttempt, _ failure: HarnessConnectionReplacementFailure
  ) -> HarnessConnectionReplacementFailure {
    let session = attempt.spec.session
    if closing || session.stopped { return .closing }
    if session.isRoot, let oldConn = attempt.oldConn, session.connection === oldConn,
      oldConn.hasExited
    {
      let exit =
        oldConn.ioQueue.sync { oldConn.exitReason }
        ?? HarnessACPExitReason(cause: nil, exitCode: nil, signal: nil, stderrTail: "")
      if exit.cause != .requested {
        onTopSessionExited(exit)
        return .closing
      }
    }
    notify(.sessionsChanged)
    session.reconcile()
    if attempt.spec.quotaVerifier?.isCurrent() == false { return .aborted }
    return failure
  }
}
