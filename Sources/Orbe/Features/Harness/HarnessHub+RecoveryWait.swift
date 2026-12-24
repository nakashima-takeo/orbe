import Foundation

/// 全候補枯渇の回復待ち（移行・解除・手動切替の一時停止）と、親の即停止。回復待ちはメモリ上だけに持ち、
/// アプリを再起動しても再開しない。
extension HarnessHub {
  /// 未配信（次ターン前・休止中の子の再開前）の全候補枯渇。上限到達の候補があれば回復待ち、無ければ即停止。
  func settleUndeliveredExhaustion(
    _ session: HarnessSession,
    detail: HarnessFallbackExhaustedDetail,
    reason: HarnessAutoFallbackReason
  ) {
    session.fallbackCycle = FallbackCycleLedger()
    if detail.hasRecoverableQuotaCandidate, let plan = fallbackPlan(for: session) {
      enterRecoveryWait(session, detail: detail, reason: reason, budget: nil, plan: plan)
      return
    }
    stopUndeliveredExhausted(session, detail: detail)
  }

  /// 未配信のまま止める。親は全候補枯渇ログを残して利用者入力をコンポーザーへ戻し（他の配信は開始しない配信として
  /// 残す）、停止バナーを立てる。子はサブツリーを止めて失敗を親へ返す。
  func stopUndeliveredExhausted(
    _ session: HarnessSession,
    detail: HarnessFallbackExhaustedDetail,
    childFailureReason: String = HarnessMessages.fallbackExhaustedStopReason
  ) {
    guard !session.isRoot else {
      var recovered: [HarnessDelivery] = []
      withDatabaseBatch {
        session.appendCommitted(.fallbackExhausted(.init(mode: .stopped, detail: detail)))
        recovered = session.takeHumanInputsDemotingOthers()
        setUnreadCompletion(true)
      }
      showRootExhaustedStopBanner(detail)
      if !recovered.isEmpty { notify(.recoveredInput(recovered)) }
      notify(.sessionsChanged)
      return
    }
    failChildWithoutTurn(session, reason: childFailureReason, fallbackExhausted: detail)
  }

  /// 回復待ちへ移る（全候補枯渇ログ・最短の解除時刻＋5 秒の再確認の予約。通知は出さない）。
  func enterRecoveryWait(
    _ session: HarnessSession,
    detail: HarnessFallbackExhaustedDetail,
    reason: HarnessAutoFallbackReason,
    budget: ActiveTurnBudget?,
    plan: HarnessSessionFallbackPlan
  ) {
    lastRecoveryWaitGeneration &+= 1
    let baseline = Self.recoveryBaseline(chain: plan.chain, policy: plan.policy)
    let nextProbeAt = recoveryServices.timing.nextProbeDate(
      recoveryDates: Self.recoveryDates(detail), backoffStep: 0, isInitial: true, now: now())
    session.fallbackCycle = FallbackCycleLedger()
    session.recoveryWait = HarnessSessionRecoveryWait(
      generation: lastRecoveryWaitGeneration, inProgressTurn: budget, reason: reason,
      detail: detail, nextProbeAt: nextProbeAt, baselineChain: plan.chain,
      baselineUsable: baseline.usable, excludedUntilTimer: baseline.launchable)
    session.appendCommitted(.fallbackExhausted(.init(mode: .waitingRecovery, detail: detail)))
    scheduleRecoveryTimer(session)
    setUnreadCompletion(false)
    notify(.sessionsChanged)
  }

  /// 候補ごとの利用可否（従量課金枠を含めて選べるか）と、評価器では選べるのに枯渇に数えた候補。
  static func recoveryBaseline(
    chain: [HarnessFallbackCandidate], policy: HarnessFallbackPolicyContext
  ) -> (usable: [HarnessFallbackCandidate: Bool], launchable: Set<HarnessFallbackCandidate>) {
    let evaluations = HarnessFallbackEvaluator.resolve(chain: chain, policy: policy).evaluations
    var usable: [HarnessFallbackCandidate: Bool] = [:]
    var launchable = Set<HarnessFallbackCandidate>()
    for (candidate, evaluation) in zip(chain, evaluations) {
      usable[candidate] = evaluation.isLaunchable
      if evaluation.isLaunchable { launchable.insert(candidate) }
    }
    return (usable, launchable)
  }

  static func recoveryDates(_ detail: HarnessFallbackExhaustedDetail) -> [Date?] {
    detail.candidates.filter(\.reason.isRecoverableQuota).map {
      $0.reason.resetAtMs.map(Date.init(millisSince1970:))
    }
  }

  func scheduleRecoveryTimer(_ session: HarnessSession) {
    guard var wait = session.recoveryWait else { return }
    wait.cancelTimer?()
    let generation = wait.generation
    let fireAt = wait.nextProbeAt
    wait.cancelTimer = recoveryServices.scheduleTimer(fireAt) { [weak self, weak session] in
      guard let self, let session, !self.closing, var current = session.recoveryWait,
        current.generation == generation, !current.isPausedForManualSwitch
      else { return }
      current.cancelTimer = nil
      current.pendingProbe = .timer
      session.recoveryWait = current
      session.reconcile()
    }
    session.recoveryWait = wait
  }

  /// 回復待ちを解き、予約中の再確認と実行中の取り直しを取り消す（記録はしない）。
  @discardableResult
  func releaseRecoveryWait(_ session: HarnessSession) -> HarnessSessionRecoveryWait? {
    guard let wait = session.recoveryWait else { return nil }
    wait.cancelTimer?()
    wait.activeProbeCanceller?()
    session.recoveryWait = nil
    session.pendingTurnContinuation = nil
    session.fallbackCycle = FallbackCycleLedger()
    return wait
  }

  /// 親の手動モデル選択の実行中は、待機データを保ったまま再確認を止める。
  func pauseRecoveryWaitForManualSwitch(_ root: HarnessSession) {
    guard var wait = root.recoveryWait else { return }
    wait.cancelTimer?()
    wait.cancelTimer = nil
    wait.pendingProbe = nil
    wait.isPausedForManualSwitch = true
    root.recoveryWait = wait
  }

  /// 手動の切替が失敗・中断したら、一時停止した回復待ちを無傷で戻す。
  func resumePausedRecoveryWait(_ root: HarnessSession) {
    guard var wait = root.recoveryWait, wait.isPausedForManualSwitch else { return }
    wait.isPausedForManualSwitch = false
    if wait.nextProbeAt <= now() { wait.pendingProbe = .timer }
    root.recoveryWait = wait
    if wait.pendingProbe == nil { scheduleRecoveryTimer(root) }
    notify(.sessionsChanged)
    root.reconcile()
  }

  /// 手動の切替の確定と同じ同期で、一時停止した親の回復待ちを解く。配信済みなら未完ターンを中断として閉じ、
  /// 未配信なら利用者入力をコンポーザーへ戻す（他の配信は開始しない配信として残す）。
  func settleRecoveryWaitAfterManualSwitch(_ session: HarnessSession) {
    guard session.recoveryWait?.isPausedForManualSwitch == true,
      let wait = releaseRecoveryWait(session)
    else { return }
    if wait.inProgressTurn != nil {
      session.appendCommitted(.cancelled(cause: .interrupt, waits: []))
      return
    }
    let recovered = session.takeHumanInputsDemotingOthers()
    if !recovered.isEmpty { notify(.recoveredInput(recovered)) }
  }

  /// 親への新しい入力で親の回復待ちを解く。配信済みなら未完ターンを中断として閉じ、未配信なら古い利用者入力も
  /// 新しい入力と一緒に配信する。
  func releaseRootRecoveryWaitForNewInput() {
    let root = rootSession
    rootExhaustedStopBanner = nil
    guard let wait = releaseRecoveryWait(root) else { return }
    // 再確認が始めた引き継ぎを、待機を解いた新しい入力より先に確定させない。
    if wait.isProbing { root.cancelInFlightHandoff() }
    if wait.inProgressTurn != nil {
      root.appendCommitted(.cancelled(cause: .interrupt, waits: []))
    }
  }

  func showRootExhaustedStopBanner(_ detail: HarnessFallbackExhaustedDetail) {
    rootExhaustedStopBanner = detail
    notify(.sessionsChanged)
  }

  func dismissRootExhaustedStopBanner() {
    guard rootExhaustedStopBanner != nil else { return }
    rootExhaustedStopBanner = nil
    notify(.sessionsChanged)
  }
}
