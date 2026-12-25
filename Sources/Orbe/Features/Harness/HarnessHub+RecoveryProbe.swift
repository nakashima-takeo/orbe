import Foundation

/// 回復待ちの再確認（タイマー・判定材料の変更）。再確認はセッションの単一直列ループの中で行い、`await` から戻るたびに
/// 待機の世代を照合する。
extension HarnessHub {
  func processRecoveryProbe(for session: HarnessSession) async {
    guard var wait = session.recoveryWait, let trigger = wait.pendingProbe,
      !wait.isPausedForManualSwitch, !wait.isProbing
    else { return }
    let generation = wait.generation
    wait.pendingProbe = nil
    wait.isProbing = true
    session.recoveryWait = wait
    defer { finishRecoveryProbe(session, generation: generation) }

    var claudeVerified = recoveryServices.hasLiveQuotaConnection(.claude)
    session.fallbackCycle = FallbackCycleLedger()
    switch trigger {
    case .timer:
      let kinds = Array(Set(wait.detail.candidates.map(\.kind))).sorted {
        $0.rawValue < $1.rawValue
      }
      guard let verified = await refreshUsageCancellably(session, kinds: kinds),
        isRecoveryWaitCurrent(session, generation: generation)
      else { return }
      session.recoveryWait?.activeProbeCanceller = nil
      session.recoveryWait?.excludedUntilTimer = []
      claudeVerified = verified.contains(.claude)
    case .policyChange:
      for candidate in wait.excludedUntilTimer {
        session.fallbackCycle.markTried(kind: candidate.kind, model: candidate.model)
      }
    }

    let cycle = HarnessAutoFallbackCycle(
      reason: wait.reason, budget: wait.inProgressTurn, allowCurrent: false,
      recovery: .init(
        generation: generation, previous: wait.detail, claudeVerified: claudeVerified))
    let run = await runAutoFallbackCycle(
      session, cycle, isValid: { isRecoveryWaitCurrent(session, generation: generation) })
    guard isRecoveryWaitCurrent(session, generation: generation) else { return }
    switch run {
    case .aborted:
      return
    case .switched(let continuation):
      resumeFromRecoveryWait(session, continuation: continuation)
    case .stayCurrent, .unavailable:
      resumeFromRecoveryWait(session, continuation: .recovered)
    case .exhausted(let detail):
      if detail.hasRecoverableQuotaCandidate {
        rescheduleRecoveryWait(session, detail: detail, afterTimer: trigger == .timer)
      } else {
        stopRecoveryWaitExhausted(session, detail: detail)
      }
    }
  }

  /// 利用枠を取り直す。待機の解除（取消口）で、取り直しの完了を待たずに `nil` で戻る（取り直し自体は裏で続く）。
  private func refreshUsageCancellably(
    _ session: HarnessSession, kinds: [HarnessAgentKind]
  ) async -> Set<HarnessAgentKind>? {
    let refresh = recoveryServices.refreshUsage
    return await withCheckedContinuation { continuation in
      let once = HarnessResumeOnce(continuation)
      session.recoveryWait?.activeProbeCanceller = { once.resume(returning: nil) }
      Task { @MainActor in once.resume(returning: await refresh(kinds)) }
    }
  }

  private func isRecoveryWaitCurrent(_ session: HarnessSession, generation: UInt64) -> Bool {
    !closing && !session.stopped && session.recoveryWait?.generation == generation
  }

  private func finishRecoveryProbe(_ session: HarnessSession, generation: UInt64) {
    guard var wait = session.recoveryWait, wait.generation == generation else { return }
    wait.isProbing = false
    wait.activeProbeCanceller = nil
    let deferred = wait.deferredPolicyChange
    wait.deferredPolicyChange = nil
    session.recoveryWait = wait
    if let deferred {
      gateRecoveryWait(session, reason: deferred)
    }
  }

  /// 切り替えた（または現在の候補が回復した）。配信済みなら同じ論理ターンを続け、未配信なら受信箱から始める。
  private func resumeFromRecoveryWait(
    _ session: HarnessSession, continuation: HarnessMessages.AutoFallbackContinuation
  ) {
    guard let wait = releaseRecoveryWait(session) else { return }
    if let budget = wait.inProgressTurn {
      session.pendingTurnContinuation = (
        budget, Self.continuationPrompt(budget: budget, continuation: continuation)
      )
    }
    notify(.sessionsChanged)
  }

  private func rescheduleRecoveryWait(
    _ session: HarnessSession, detail: HarnessFallbackExhaustedDetail, afterTimer: Bool
  ) {
    guard var wait = session.recoveryWait, let plan = fallbackPlan(for: session) else { return }
    let baseline = Self.recoveryBaseline(chain: plan.chain, policy: plan.policy)
    if afterTimer { wait.backoffStep += 1 }
    wait.detail = detail
    wait.baselineChain = plan.chain
    wait.baselineUsable = baseline.usable
    wait.excludedUntilTimer = baseline.launchable
    wait.nextProbeAt = recoveryServices.timing.nextProbeDate(
      recoveryDates: Self.recoveryDates(detail), backoffStep: max(0, wait.backoffStep - 1),
      isInitial: wait.backoffStep == 0, now: now())
    session.recoveryWait = wait
    session.fallbackCycle = FallbackCycleLedger()
    scheduleRecoveryTimer(session)
    notify(.sessionsChanged)
  }

  /// 上限到達の候補が無くなった（温存・アダプタ不可・切替失敗だけ）。回復を待たずに止める。
  private func stopRecoveryWaitExhausted(
    _ session: HarnessSession, detail: HarnessFallbackExhaustedDetail
  ) {
    guard let wait = releaseRecoveryWait(session) else { return }
    guard wait.inProgressTurn != nil else {
      stopUndeliveredExhausted(session, detail: detail)
      return
    }
    session.activityStartedAt = nil
    onSessionTurnEnded(
      session,
      result: .failed(
        HarnessTurnFailure(
          message: HarnessMessages.fallbackExhaustedStopReason,
          kind: .fallbackExhausted(detail))))
    notify(.sessionsChanged)
  }

  /// 判定材料（温存・従量課金枠・優先順・切替条件・利用枠・アダプタ構成）の変更を全回復待ちへ届ける。
  func handleFallbackPolicyChange(_ reason: HarnessFallbackPolicyChangeReason) {
    guard !closing else { return }
    reevaluateRootExhaustedStopBanner()
    for session in sessionList where session.recoveryWait != nil {
      gateRecoveryWait(session, reason: reason)
    }
  }

  /// 親の現在の候補か、親の優先順のどれかが使えるようになっていれば、停止バナーを下ろす。
  private func reevaluateRootExhaustedStopBanner() {
    guard rootExhaustedStopBanner != nil, let launch = fallbackLaunchContextProvider?() else {
      return
    }
    let root = rootSession
    let chain = fallbackPlan(for: root)?.chain ?? []
    let currentUsable = evaluateCurrent(root, policy: launch.policy).isLaunchable
    if currentUsable
      || HarnessFallbackEvaluator.resolve(chain: chain, policy: launch.policy).selected != nil
    {
      dismissRootExhaustedStopBanner()
    }
  }

  /// 待機の基準から使えるようになった候補があるか。タイマーまで除外していた候補が使えなくなったら、除外を解いて
  /// 基準を不可へ戻す（次に使えるようになったときを遷移として拾う）。
  private static func detectOpenedCandidate(
    in wait: inout HarnessSessionRecoveryWait,
    plan: HarnessSessionFallbackPlan,
    reason: HarnessFallbackPolicyChangeReason
  ) -> Bool {
    let evaluations = HarnessFallbackEvaluator.resolve(chain: plan.chain, policy: plan.policy)
      .evaluations
    var opened = false
    for (candidate, evaluation) in zip(plan.chain, evaluations) {
      if wait.excludedUntilTimer.contains(candidate), !evaluation.isLaunchable {
        wait.baselineUsable[candidate] = false
        wait.excludedUntilTimer.remove(candidate)
      }
      guard evaluation.isLaunchable else { continue }
      if case .adapterConfiguration(let changedKinds) = reason,
        changedKinds.contains(candidate.kind)
      {
        wait.excludedUntilTimer.remove(candidate)
        opened = true
      } else if !wait.baselineChain.contains(candidate) {
        opened = true
      } else if wait.baselineUsable[candidate] == false,
        !wait.excludedUntilTimer.contains(candidate)
      {
        opened = true
      }
    }
    return opened
  }

  /// ベースライン遷移ゲート。待機入り・直近の再確認から使えるようになった候補（新規追加・不可から可・構成を
  /// 変えた CLI）があるか、上限到達の候補が無くなったときだけ再確認を前倒しする。それ以外は表示と予約だけを更新する。
  func gateRecoveryWait(_ session: HarnessSession, reason: HarnessFallbackPolicyChangeReason) {
    guard var wait = session.recoveryWait, !wait.isPausedForManualSwitch,
      wait.pendingProbe == nil
    else { return }
    if wait.isProbing {
      if case .usage = reason { return }
      wait.deferredPolicyChange = reason
      session.recoveryWait = wait
      return
    }
    guard let plan = fallbackPlan(for: session) else {
      requestRecoveryProbe(session, reason: reason)
      return
    }
    let opened = Self.detectOpenedCandidate(in: &wait, plan: plan, reason: reason)
    let detail = Self.exhaustedDetail(
      chain: plan.chain, policy: plan.policy, ledger: FallbackCycleLedger(), reason: wait.reason,
      previous: wait.detail)
    session.recoveryWait = wait
    if opened || !detail.hasRecoverableQuotaCandidate {
      requestRecoveryProbe(session, reason: reason)
      return
    }
    wait.detail = detail
    wait.baselineChain = plan.chain
    wait.baselineUsable = Self.recoveryBaseline(chain: plan.chain, policy: plan.policy).usable
    // 予約済みの再確認は後ろへずらさない（判定材料の変更が届くたびに延びると、いつまでも再確認しない）。
    let computed = recoveryServices.timing.nextProbeDate(
      recoveryDates: Self.recoveryDates(detail), backoffStep: max(0, wait.backoffStep - 1),
      isInitial: wait.backoffStep == 0, now: now())
    let next = min(wait.nextProbeAt, computed)
    let reschedule = next != wait.nextProbeAt
    wait.nextProbeAt = next
    session.recoveryWait = wait
    if reschedule { scheduleRecoveryTimer(session) }
    notify(.sessionsChanged)
  }

  private func requestRecoveryProbe(
    _ session: HarnessSession, reason: HarnessFallbackPolicyChangeReason
  ) {
    guard var wait = session.recoveryWait else { return }
    wait.cancelTimer?()
    wait.cancelTimer = nil
    wait.pendingProbe = .policyChange(reason)
    session.recoveryWait = wait
    session.reconcile()
  }
}

/// 先に届いた結果だけで継続を 1 回だけ再開する（取消と完了の競合用）。
@MainActor
private final class HarnessResumeOnce<Value> {
  private var continuation: CheckedContinuation<Value, Never>?

  init(_ continuation: CheckedContinuation<Value, Never>) {
    self.continuation = continuation
  }

  func resume(returning value: Value) {
    guard let continuation else { return }
    self.continuation = nil
    continuation.resume(returning: value)
  }
}
