import Foundation

extension HarnessSession {
  func reconcile() {
    guard pumpTask == nil, nextPumpStep() != nil else { return }
    pumpTask = Task { @MainActor [weak self] in
      await self?.runPump()
    }
  }

  private func canRunRecoveryProbe(switchingApproval: Bool) -> Bool {
    guard let wait = recoveryWait else { return false }
    return wait.pendingProbe != nil && !wait.isProbing && !wait.isPausedForManualSwitch
      && !switchingApproval && configChange == nil && !isReplacingConnection
  }

  private var isDormantChildResumable: Bool {
    !isRoot && !opening && agentSessionId != nil && hasStartingInbox
  }

  private enum PumpStep {
    case releaseFinishedConnection
    case probeRecovery
    case resumeContinuation
    case connect
    case startTurn
    case releaseIdleConnection
  }

  private func nextPumpStep() -> PumpStep? {
    if process == .ready, stopped || (connection?.hasExited ?? true) {
      return .releaseFinishedConnection
    }
    guard !stopped, let host else { return nil }
    let switchingApproval = host.isApprovalPolicySwitching
    if recoveryWait != nil {
      return canRunRecoveryProbe(switchingApproval: switchingApproval) ? .probeRecovery : nil
    }
    if pendingTurnContinuation != nil {
      guard process == .ready, !switchingApproval, configChange == nil, !isReplacingConnection
      else { return nil }
      return .resumeContinuation
    }
    if process == .none, opening || (!isRoot && hasStartingInbox) { return .connect }
    if process == .ready, configChange == nil, !isReplacingConnection, !switchingApproval,
      hasStartingInbox
    {
      return .startTurn
    }
    if process == .ready, !isRoot, !switchingApproval, waits.isEmpty {
      return .releaseIdleConnection
    }
    return nil
  }

  private func runPump() async {
    defer { pumpTask = nil }
    while let step = nextPumpStep() {
      guard await perform(step) else { return }
    }
  }

  private func perform(_ step: PumpStep) async -> Bool {
    switch step {
    case .releaseFinishedConnection:
      return await releaseFinishedConnection()
    case .releaseIdleConnection:
      await releaseConnection(exited: false)
    case .resumeContinuation:
      guard let host else { return false }
      await resumeContinuationFromPump(host: host)
    case .probeRecovery:
      guard let host else { return false }
      await host.processRecoveryProbe(for: self)
    case .connect:
      guard let host else { return false }
      return await connectFromPump(host: host, switchingApproval: host.isApprovalPolicySwitching)
    case .startTurn:
      guard let host else { return false }
      await startTurnFromPump(host: host)
    }
    return true
  }

  private func releaseFinishedConnection() async -> Bool {
    if isRoot, !stopped, let conn = connection, conn.hasExited {
      let reason =
        conn.ioQueue.sync { conn.exitReason }
        ?? HarnessACPExitReason(cause: nil, exitCode: nil, signal: nil, stderrTail: "")
      if reason.cause != .requested {
        host?.onTopSessionExited(reason)
        return false
      }
    }
    let exited = !stopped && (connection?.hasExited ?? false)
    await releaseConnection(exited: exited)
    return true
  }

  private func connectFromPump(host: HarnessSessionHost, switchingApproval: Bool) async -> Bool {
    if isDormantChildResumable {
      guard !switchingApproval else { return false }
      if case .handled = await host.autoFallbackBeforeTurn(self) { return true }
      guard process == .none, isDormantChildResumable else { return true }
    }
    await connectConnection()
    return true
  }

  func markInputWaitingEntryRecorded() {
    guard let index = inbox.firstIndex(where: \.startsTurn) else { return }
    inbox[index].recovery = .waitingEntryRecorded(
      connectionToken: connectionToken, modelRevision: currentModelRevision)
  }

  func markInputRecovered(switched: Bool) {
    guard let index = inbox.firstIndex(where: \.startsTurn) else { return }
    inbox[index].recovery =
      switched
      ? .recoveredSwitched(connectionToken: connectionToken, modelRevision: currentModelRevision)
      : .recoveredSameCandidate(
        connectionToken: connectionToken, modelRevision: currentModelRevision)
  }

  private var inputRecovery: HarnessInboxItem.Recovery? {
    inbox.first(where: \.startsTurn)?.recovery
  }

  private var matchesRecoveredInput: Bool {
    inputRecovery?.matches(
      connectionToken: connectionToken, modelRevision: currentModelRevision) == true
  }

  var hasRecoveredInputForConnection: Bool {
    matchesRecoveredInput && inputRecovery?.isRecoveredLaunch == true
  }

  var needsWaitingEntry: Bool {
    !matchesRecoveredInput || inputRecovery?.needsWaitingEntry == true
  }

  var isResumingFromRecovery: Bool {
    recoveryWait != nil || pendingTurnContinuation != nil || hasRecoveredInputForConnection
  }

  var hasRecoveryTracking: Bool {
    recoveryWait != nil || pendingTurnContinuation != nil || inputRecovery != nil
  }

  private var canStartTurn: Bool { process == .ready && hasStartingInbox && !stopped }

  private func startTurnFromPump(host: HarnessSessionHost) async {
    guard await syncApprovalPolicyBeforeTurnIfNeeded() else { return }
    if await host.applyNextTurnModel(self) == .handled { return }
    guard case .proceed(var agyManualRetry) = await host.autoFallbackBeforeTurn(self) else {
      return
    }
    if await host.sendEffortBeforeTurn(self) {
      guard canStartTurn,
        case .proceed(let refreshedRetry) = await host.autoFallbackBeforeTurn(self)
      else { return }
      agyManualRetry = refreshedRetry
    }
    guard canStartTurn else { return }
    await runTurn(agyManualRetry: agyManualRetry)
  }

  private func resumeContinuationFromPump(host: HarnessSessionHost) async {
    _ = await host.sendEffortBeforeTurn(self)
    guard process == .ready, !stopped, !host.holdContinuationIfUnavailable(self),
      let pending = pendingTurnContinuation
    else { return }
    pendingTurnContinuation = nil
    await resumeDeliveredTurn(pending.budget, continuation: pending.continuation)
  }
}
