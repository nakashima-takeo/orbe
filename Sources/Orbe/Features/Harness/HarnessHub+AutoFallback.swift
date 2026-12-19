import Foundation

/// 対象セッションの優先順と判定材料。
struct HarnessSessionFallbackPlan {
  let launch: HarnessFallbackLaunchContext
  let chain: [HarnessFallbackCandidate]

  var policy: HarnessFallbackPolicyContext { launch.policy }
}

/// 未試行の候補から選んだ次の行き先。
enum HarnessFallbackSelection: Equatable {
  /// 現在の CLI・モデルのまま進める。
  case stayCurrent
  case candidate(HarnessFallbackCandidate, rank: Int)
  case exhausted
}

/// 1 待機サイクルの自動引き継ぎの結果。
enum HarnessAutoFallbackRun: Equatable {
  case switched(HarnessMessages.AutoFallbackContinuation)
  case stayCurrent
  case exhausted(HarnessFallbackExhaustedDetail)
  /// 優先順が空になった・判定材料を取れない（自動引き継ぎの対象外）。
  case unavailable
  case aborted
}

/// 自動引き継ぎ 1 周の条件。
struct HarnessAutoFallbackCycle {
  let reason: HarnessAutoFallbackReason
  /// 途中で引き継ぐ配信済みのターン（ターン開始前は `nil`）。
  let budget: ActiveTurnBudget?
  /// 現在の候補が使えるならそのまま続けてよいか（ターン開始前の評価だけ）。
  let allowCurrent: Bool
  /// 回復待ちからの再開（回復待ち以外は `nil`）。
  var recovery: Recovery?

  struct Recovery {
    /// 再確認した回復待ちの世代（引き継ぎの確定時に、待機が続いているかを照合する）。
    let generation: UInt64
    /// 直前の待機の全候補枯渇の詳細（理由の引き継ぎに使う）。
    let previous: HarnessFallbackExhaustedDetail?
    /// `claude` の実回復を利用枠の再取得で確かめ済みか。
    let claudeVerified: Bool
  }
}

/// 途中・次ターン前・休止中の子の再開前の自動引き継ぎ。候補は u2 の 2 パス解決（`HarnessFallbackEvaluator.resolve`）を
/// 未試行の候補へ絞った優先順へそのまま適用して選び、1 待機サイクルで優先順を最大 1 周までに抑える。
extension HarnessHub {
  /// 親と役割なしの子は全体の優先順、役割ありの子は役割の実効優先順。明示指定の子・優先順が空なら `nil`。
  func fallbackPlan(for session: HarnessSession) -> HarnessSessionFallbackPlan? {
    guard !session.autoFallbackDisabled, let launch = fallbackLaunchContextProvider?() else {
      return nil
    }
    let chain: [HarnessFallbackCandidate]
    if !session.isRoot, let role = session.role {
      chain =
        launch.config.resolveRoleFallbackPriority(for: role, workspaceId: launch.workspaceId)
        .effectiveChain
    } else {
      chain = launch.config.resolveGlobalFallbackPriority(workspaceId: launch.workspaceId).effective
    }
    return chain.isEmpty ? nil : HarnessSessionFallbackPlan(launch: launch, chain: chain)
  }

  func evaluateCurrent(
    _ session: HarnessSession, policy: HarnessFallbackPolicyContext
  ) -> HarnessCandidateEvaluation {
    HarnessFallbackEvaluator.evaluate(
      kind: session.kind, model: session.currentModel, policy: policy)
  }

  /// 定額枠で使える未試行の候補を優先順に選び、無ければ（`allowCurrent` なら現在の従量課金枠、次に）従量課金枠で
  /// 使える未試行の候補を選ぶ。
  func selectFallbackCandidate(
    _ session: HarnessSession, plan: HarnessSessionFallbackPlan, allowCurrent: Bool
  ) -> HarnessFallbackSelection {
    let ledger = session.fallbackCycle
    let untried = plan.chain.filter { !ledger.hasTried($0) && !ledger.isRuntimeExceeded($0) }
    let resolution = HarnessFallbackEvaluator.resolve(chain: untried, policy: plan.policy)
    func pick(_ index: Int) -> HarnessFallbackSelection {
      let candidate = untried[index]
      if session.process == .ready, candidate.kind == session.kind,
        candidate.model == session.currentModel
      {
        return .stayCurrent
      }
      return .candidate(candidate, rank: (plan.chain.firstIndex(of: candidate) ?? index) + 1)
    }
    if let index = resolution.selectedIndex, resolution.evaluations[index].isUsable {
      return pick(index)
    }
    if allowCurrent, evaluateCurrent(session, policy: plan.policy).isLaunchable {
      return .stayCurrent
    }
    if let index = resolution.selectedIndex { return pick(index) }
    return .exhausted
  }

  /// 次ターン前・休止中の子の再開前の事前評価。受信箱は取り出さずに置いたまま切り替える。
  func autoFallbackBeforeTurn(_ session: HarnessSession) async -> HarnessPreTurnFallbackOutcome {
    guard !closing, !session.stopped, let launch = fallbackLaunchContextProvider?() else {
      return .proceed
    }
    let current = evaluateCurrent(session, policy: launch.policy)
    if current.isUsable { return .proceed }
    if session.autoFallbackDisabled {
      guard !current.isLaunchable else { return .proceed }
      let reason =
        HarnessFallbackExhaustedCandidateReason(
          evaluation: current, threshold: launch.policy.threshold)
        ?? .quotaExhausted(poolLabel: nil, resetAtMs: nil)
      let detail = HarnessFallbackExhaustedDetail(candidates: [
        HarnessFallbackExhaustedCandidate(
          kind: session.kind, model: session.currentModel, reason: reason)
      ])
      failChildWithoutTurn(
        session, reason: HarnessMessages.fallbackDisabledUnavailableReason,
        fallbackExhausted: detail)
      return .handled
    }
    guard let plan = fallbackPlan(for: session) else { return .proceed }
    let reason = HarnessAutoFallbackReason(evaluation: current, threshold: plan.policy.threshold)
    let run = await runAutoFallbackCycle(
      session, HarnessAutoFallbackCycle(reason: reason, budget: nil, allowCurrent: true),
      isValid: { session.hasStartingInbox })
    switch run {
    case .switched:
      return .handled
    case .stayCurrent, .unavailable:
      return .proceed
    case .aborted:
      session.fallbackCycle = FallbackCycleLedger()
      return .handled
    case .exhausted(let detail):
      settleUndeliveredExhaustion(session, detail: detail, reason: reason)
      return .handled
    }
  }

  /// 配信済みターンの上限到達。切り替えたら同じ論理ターンを続け、全候補が使えなければ回復待ちか即停止へ移す。
  func handleTurnQuotaExceeded(
    _ session: HarnessSession, failure: HarnessTurnFailure, budget: ActiveTurnBudget
  ) async -> HarnessTurnQuotaHandling {
    guard !closing, !session.stopped, case .quotaExceeded(let exceeded) = failure.kind,
      let plan = fallbackPlan(for: session)
    else { return .notApplicable }
    let reason = HarnessAutoFallbackReason(
      evaluation: evaluateCurrent(session, policy: plan.policy), threshold: plan.policy.threshold,
      exceededResetAt: exceeded.resetsAt)
    session.fallbackCycle.markRuntimeExceeded(kind: session.kind, model: session.currentModel)
    let turnState = session.turn
    let run = await runAutoFallbackCycle(
      session, HarnessAutoFallbackCycle(reason: reason, budget: budget, allowCurrent: false),
      isValid: { turnState?.cancelled == nil && turnState?.forcedFailureReason == nil })
    switch run {
    case .switched(let continuation):
      return .continuePrompt(Self.continuationPrompt(budget: budget, continuation: continuation))
    case .stayCurrent, .unavailable, .aborted:
      return .notApplicable
    case .exhausted(let detail):
      session.fallbackCycle = FallbackCycleLedger()
      guard detail.hasRecoverableQuotaCandidate else {
        return .finish(
          .failed(
            HarnessTurnFailure(
              message: HarnessMessages.fallbackExhaustedStopReason,
              kind: .fallbackExhausted(detail))))
      }
      enterRecoveryWait(session, detail: detail, reason: reason, budget: budget, plan: plan)
      return .suspended
    }
  }

  static func continuationPrompt(
    budget: ActiveTurnBudget, continuation: HarnessMessages.AutoFallbackContinuation
  ) -> String {
    budget.hasProgress
      ? HarnessMessages.autoFallbackContinuePrompt(
        continuation, originalDeliveries: budget.originalDeliveries)
      : HarnessMessages.formatTurnPrompt(budget.originalDeliveries)
  }

  /// 未試行の候補へ順に切り替える（失敗・未回復なら次の候補へ）。`isValid` が偽になったら打ち切る。
  func runAutoFallbackCycle(
    _ session: HarnessSession,
    _ cycle: HarnessAutoFallbackCycle,
    isValid: () -> Bool
  ) async -> HarnessAutoFallbackRun {
    let reason = cycle.reason
    let recovered = cycle.recovery != nil
    while true {
      guard !closing, !session.stopped, isValid() else { return .aborted }
      if isApprovalPolicySwitching {
        await waitForApprovalPolicySwitchToFinish()
        continue
      }
      guard let plan = fallbackPlan(for: session) else { return .unavailable }
      switch selectFallbackCandidate(session, plan: plan, allowCurrent: cycle.allowCurrent) {
      case .stayCurrent:
        return .stayCurrent
      case .exhausted:
        return .exhausted(
          Self.exhaustedDetail(
            chain: plan.chain, policy: plan.policy, ledger: session.fallbackCycle,
            reason: reason, previous: cycle.recovery?.previous))
      case .candidate(let candidate, let rank):
        let evaluation = HarnessFallbackEvaluator.evaluate(
          kind: candidate.kind, model: candidate.model, policy: plan.policy)
        let needsVerify =
          candidate.kind == .claude && cycle.recovery?.claudeVerified == false
          && (candidate.kind != session.kind || session.process != .ready)
        let previousKind = session.kind
        let result = await switchSession(
          session,
          to: AutoSwitchTarget(
            candidate: candidate, trigger: reason.trigger,
            meta: reason.meta(recoveredFromWait: recovered, candidateRank: rank),
            budget: cycle.budget, recoveryGeneration: cycle.recovery?.generation,
            verifyQuota: needsVerify
              ? makeQuotaVerifier(candidate, requiresPlan: evaluation.isUsable) : nil))
        switch result {
        case .switched:
          return .switched(candidate.kind == previousKind ? .modelSwitched : .handedOff)
        case .quotaStillExhausted:
          session.fallbackCycle.markRuntimeExceeded(kind: candidate.kind, model: candidate.model)
        case .failed(let message):
          session.fallbackCycle.switchFailuresByCandidate[candidate] =
            HarnessTextSanitizer.sanitizeErrorMessage(
              message, fallback: HarnessMessages.autoFallbackSwitchFailedReason)
        case .aborted:
          return .aborted
        }
      }
    }
  }

  /// 全候補枯渇の各候補の理由（切替失敗 → 評価器の理由 → 実行時の上限到達 → 直前の待機の理由の順）。
  static func exhaustedDetail(
    chain: [HarnessFallbackCandidate],
    policy: HarnessFallbackPolicyContext,
    ledger: FallbackCycleLedger,
    reason: HarnessAutoFallbackReason?,
    previous: HarnessFallbackExhaustedDetail?
  ) -> HarnessFallbackExhaustedDetail {
    let candidates = chain.map { candidate in
      let evaluation = HarnessFallbackEvaluator.evaluate(
        kind: candidate.kind, model: candidate.model, policy: policy)
      let resolved: HarnessFallbackExhaustedCandidateReason
      if let message = ledger.switchFailuresByCandidate[candidate] {
        resolved = .switchFailed(detail: message)
      } else if let fromEvaluation = HarnessFallbackExhaustedCandidateReason(
        evaluation: evaluation, threshold: policy.threshold)
      {
        resolved = fromEvaluation
      } else if ledger.isRuntimeExceeded(candidate) {
        resolved = .quotaExhausted(poolLabel: reason?.poolLabel, resetAtMs: reason?.resetAtMs)
      } else if let earlier = previous?.candidates.first(where: {
        $0.kind == candidate.kind && $0.model == candidate.model
      }) {
        resolved = earlier.reason
      } else {
        resolved = .quotaExhausted(poolLabel: nil, resetAtMs: nil)
      }
      return HarnessFallbackExhaustedCandidate(
        kind: candidate.kind, model: candidate.model, reason: resolved)
    }
    return HarnessFallbackExhaustedDetail(candidates: candidates)
  }
}

extension HarnessAutoFallbackReason {
  /// 現在の CLI・モデルが使えない理由から契機を決める（評価器へ反映されていない実行時の上限到達は上限切替）。
  init(
    evaluation: HarnessCandidateEvaluation,
    threshold: HarnessFallbackThreshold,
    exceededResetAt: Date? = nil
  ) {
    switch HarnessFallbackExhaustedCandidateReason(evaluation: evaluation, threshold: threshold) {
    case .quotaExhausted(let poolLabel, let resetAtMs):
      self.init(
        trigger: .quotaExhausted, poolLabel: poolLabel, thresholdPercent: nil,
        resetAtMs: resetAtMs ?? exceededResetAt.map(HarnessConversationPersistence.millis))
    case .thresholdReached(let poolLabel, let percent, let resetAtMs):
      self.init(
        trigger: .thresholdReached, poolLabel: poolLabel, thresholdPercent: percent,
        resetAtMs: resetAtMs)
    case .poolReserved:
      self.init(trigger: .poolReserved, poolLabel: nil, thresholdPercent: nil, resetAtMs: nil)
    case .adapterUnavailable:
      self.init(
        trigger: .adapterUnavailable, poolLabel: nil, thresholdPercent: nil, resetAtMs: nil)
    case .switchFailed, nil:
      self.init(
        trigger: .quotaExhausted, poolLabel: nil, thresholdPercent: nil,
        resetAtMs: exceededResetAt.map(HarnessConversationPersistence.millis))
    }
  }
}
