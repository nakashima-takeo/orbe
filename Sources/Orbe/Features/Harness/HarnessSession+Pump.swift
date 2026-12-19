import Foundation

/// セッションの単一直列ループ（接続・回復待ちの再確認・ターン開始前の自動引き継ぎ・ターン実行・子の自動休止）。
/// 自動引き継ぎと回復待ちの再確認はすべてこのループの中で直列に行う。
extension HarnessSession {
  func reconcile() {
    guard pumpTask == nil, nextPumpStep() != nil else { return }
    pumpTask = Task { @MainActor [weak self] in
      await self?.runPump()
    }
  }

  /// 回復待ちの再確認を今実行できるか（承認ポリシー・モデルの切替中と、親の手動切替による一時停止中は待つ）。
  private func canRunRecoveryProbe(switchingApproval: Bool) -> Bool {
    guard let wait = recoveryWait else { return false }
    return wait.pendingProbe != nil && !wait.isProbing && !wait.isPausedForManualSwitch
      && !switchingApproval && !isModelSwitching && !isHandoffInProgress
  }

  private var isDormantChildResumable: Bool {
    !isRoot && !opening && agentSessionId != nil && hasStartingInbox
  }

  /// ループが次に進める 1 手。
  private enum PumpStep {
    case releaseFinishedConnection
    case probeRecovery
    case resumeContinuation
    case connect
    case startTurn
    case releaseIdleConnection
  }

  /// 今進める 1 手（無ければ `nil`）。ループの起動判定とループ本体の両方がこれに従う。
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
      guard process == .ready, !switchingApproval, !isModelSwitching, !isHandoffInProgress
      else { return nil }
      return .resumeContinuation
    }
    if process == .none, opening || (!isRoot && hasStartingInbox) { return .connect }
    if process == .ready, !isModelSwitching, !isHandoffInProgress, !switchingApproval,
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

  /// 1 手を実行する。ループを抜けるとき（親の接続の要求外の終了・承認ポリシーの切替待ち・会話の終了）は `false`。
  private func perform(_ step: PumpStep) async -> Bool {
    switch step {
    case .releaseFinishedConnection:
      return await releaseFinishedConnection()
    case .releaseIdleConnection:
      await releaseConnection(exited: false)
    case .resumeContinuation:
      guard let continuation = pendingTurnContinuation else { return true }
      pendingTurnContinuation = nil
      await resumeDeliveredTurn(continuation.budget, prompt: continuation.prompt)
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

  /// 停止・終了した接続を手放す。親の接続が要求外で終了したときは会話へ知らせてループを抜ける（`false`）。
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

  /// 接続を始める。休止中の子は、接続の前にターン開始前の自動引き継ぎを試す（承認ポリシーの切替中は待つ: `false`）。
  private func connectFromPump(host: HarnessSessionHost, switchingApproval: Bool) async -> Bool {
    if isDormantChildResumable {
      guard !switchingApproval else { return false }
      if await host.autoFallbackBeforeTurn(self) == .handled { return true }
      guard process == .none, isDormantChildResumable else { return true }
    }
    await connectConnection()
    return true
  }

  /// 承認ポリシーを同期し、ターン開始前の自動引き継ぎを経てからターンを実行する。
  private func startTurnFromPump(host: HarnessSessionHost) async {
    guard await syncApprovalPolicyBeforeTurnIfNeeded() else { return }
    if await host.autoFallbackBeforeTurn(self) == .handled { return }
    guard process == .ready, hasStartingInbox, !stopped else { return }
    await runTurn()
  }
}
