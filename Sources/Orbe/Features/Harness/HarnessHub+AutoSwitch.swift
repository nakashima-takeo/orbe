import Foundation

struct HarnessAutoSwitchTarget {
  let candidate: HarnessFallbackCandidate
  let trigger: HarnessHandoffTrigger
  let meta: HarnessHandoffReasonMeta
  let budget: ActiveTurnBudget?
  let recoveryGeneration: UInt64?
  let quotaVerifier: HarnessQuotaVerifier?
}

extension HarnessHub {
  typealias AutoSwitchTarget = HarnessAutoSwitchTarget

  func switchSession(
    _ session: HarnessSession, to target: AutoSwitchTarget
  ) async -> HarnessAutoSwitchResult {
    guard let verifier = target.quotaVerifier else {
      return await performSessionSwitch(session, to: target)
    }
    guard verifier.isCurrent() else { return .aborted }
    session.recoveryWait?.activeVerifyKind = target.candidate.kind
    session.recoveryWait?.activeVerifyCanceller = { [weak session] in
      session?.inFlightHandoff?.task.cancel()
      session?.connectTask?.cancel()
    }
    defer {
      if session.recoveryWait?.generation == target.recoveryGeneration {
        session.recoveryWait?.activeVerifyKind = nil
        session.recoveryWait?.activeVerifyCanceller = nil
      }
    }
    return await performSessionSwitch(session, to: target)
  }

  private func performSessionSwitch(
    _ session: HarnessSession, to target: AutoSwitchTarget
  ) async -> HarnessAutoSwitchResult {
    let candidate = target.candidate
    session.fallbackCycle.markTried(kind: candidate.kind, model: candidate.model)
    if candidate.kind != session.kind {
      let spec = SessionHandoffSpec(
        session: session,
        targetKind: candidate.kind,
        initialModel: candidate.model,
        initialModelMode: .required,
        trigger: target.trigger,
        reasonMeta: target.meta,
        contextEntryLimit: target.budget.flatMap {
          $0.hasProgress ? nil : $0.turnStartCommittedCount
        },
        inProgressTurnHint: target.budget?.hasProgress == true,
        recoveryGeneration: target.recoveryGeneration,
        quotaVerifier: target.quotaVerifier)
      switch await executeSessionHandoff(spec) {
      case .switched: return .switched
      case .notSelected: return .notSelected
      case .aborted: return .aborted
      case .rejected(let reason): return .failed(reason)
      }
    }
    if session.process == .ready, session.connection != nil {
      return await executeAutoModelSwitch(
        session, model: candidate.model, trigger: target.trigger)
    }
    let modelOverride = candidate.model == session.currentModel ? nil : candidate.model
    let result = await session.attemptResumeConnection(
      modelOverride: modelOverride, quotaVerifier: target.quotaVerifier)
    if result == .switched, let modelOverride, !closing {
      session.appendCommitted(
        .model(
          HarnessModelEntry(
            result: .switched, requested: modelOverride, current: session.currentModel,
            options: session.currentModelChoice?.options ?? [], error: nil,
            trigger: target.trigger)))
      notify(.sessionsChanged)
    }
    return result
  }

  func executeAutoModelSwitch(
    _ session: HarnessSession, model: String, trigger: HarnessHandoffTrigger
  ) async -> HarnessAutoSwitchResult {
    guard let conn = session.connection, session.process == .ready else {
      return .failed(HarnessMessages.autoFallbackSwitchFailedReason)
    }
    guard let choice = session.currentModelChoice,
      choice.options.contains(where: { $0.value == model })
    else {
      return .failed(HarnessMessages.autoFallbackModelNotInOptions(model))
    }
    let token = session.connectionToken
    session.isModelSwitching = true
    notify(.sessionsChanged)
    let outcome: Result<String, Error>
    do {
      outcome = .success(try await conn.setModel(model))
    } catch {
      outcome = .failure(error)
    }
    session.isModelSwitching = false
    guard !closing, !session.stopped, session.connection === conn,
      session.connectionToken == token
    else { return .aborted }
    switch outcome {
    case .success(let actual):
      let updated = HarnessModelChoice(
        configId: choice.configId, currentValue: actual,
        options: conn.modelChoice()?.options ?? choice.options)
      let result: HarnessAutoSwitchResult = withDatabaseBatch {
        session.applyModelSwitch(actual: actual, choice: updated)
        guard actual == model else { return .failed(HarnessMessages.requiredModelMismatch) }
        session.appendCommitted(
          .model(
            HarnessModelEntry(
              result: .switched, requested: model, current: actual, options: updated.options,
              error: nil, trigger: trigger)))
        return .switched
      }
      recordModelChoice(updated, for: session.kind)
      notify(.sessionsChanged)
      return result
    case .failure(let error):
      if session.isRoot, case HarnessACPError.processExited(let reason) = error,
        reason.cause != .requested
      {
        onTopSessionExited(reason)
        return .aborted
      }
      return .failed(HarnessSession.describeError(error))
    }
  }

  func makeQuotaVerifier(
    _ candidate: HarnessFallbackCandidate,
    for session: HarnessSession,
    recoveryGeneration: UInt64?,
    adapterGeneration: UInt64
  ) -> HarnessQuotaVerifier {
    let isCurrent: @MainActor () -> Bool = { [weak self, weak session] in
      guard let self, let session else { return false }
      return !Task.isCancelled && !self.closing && !session.stopped
        && session.recoveryWait?.generation == recoveryGeneration
        && (self.adapterConfigurationGenerations[candidate.kind] ?? 0) == adapterGeneration
    }
    return HarnessQuotaVerifier(isCurrent: isCurrent) { [weak self, weak session] conn in
      guard let self, let session, isCurrent() else { return .aborted }
      let outcome = await self.fetchRecoveryQuota(conn, for: session)
      guard isCurrent() else { return .aborted }
      if case .failed = outcome {
        session.fallbackCycle.markRuntimeExceeded(kind: candidate.kind, model: candidate.model)
        return .notSelected
      }
      let choice = self.applyRecoveryQuota(
        outcome, from: conn, kind: candidate.kind, sessionId: session.id)
      guard isCurrent() else { return .aborted }
      guard let plan = self.fallbackPlan(for: session) else { return .notSelected }
      let model = conn.info.effectiveModel(choice: choice, fallback: candidate.model)
      let resolution = HarnessFallbackEvaluator.resolve(
        chain: plan.untried(in: session.fallbackCycle, including: candidate),
        policy: plan.policy, verified: (candidate, model))
      if resolution.selected?.key == candidate.key { return .verified }
      guard let index = resolution.chain.firstIndex(where: { $0.key == candidate.key }) else {
        return .notSelected
      }
      let evaluation = resolution.evaluations[index]
      if !evaluation.isLaunchable {
        session.fallbackCycle.recordUnavailability(
          of: candidate.key, evaluation: evaluation, threshold: plan.policy.threshold)
      } else if session.fallbackCycle.yieldedCandidates.insert(candidate.key).inserted {
        session.fallbackCycle.triedCandidates.remove(candidate.key)
      } else {
        session.fallbackCycle.failureReasons[candidate.key] =
          HarnessFallbackExhaustedCandidateReason(
            evaluation: evaluation, threshold: plan.policy.threshold)
          ?? .switchFailed(detail: HarnessMessages.higherPriorityPlanSelected)
      }
      return .notSelected
    }
  }

  private func fetchRecoveryQuota(
    _ conn: HarnessACPConnection, for session: HarnessSession
  ) async -> QuotaFetchOutcome {
    guard conn.info.supportsQuota else { return .unsupported }
    let timeout = recoveryServices.timing.claudeQuotaVerifyTimeout
    let task = Task { await Self.fetchQuotaStatus(conn, timeout: timeout) }
    session.recoveryWait?.activeVerifyCanceller = { task.cancel() }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func applyRecoveryQuota(
    _ outcome: QuotaFetchOutcome, from conn: HarnessACPConnection,
    kind: HarnessAgentKind, sessionId: String
  ) -> HarnessModelChoice? {
    let choice = conn.modelChoice()
    let previous = suppressingModelOptionsSessionId
    suppressingModelOptionsSessionId = sessionId
    defer { suppressingModelOptionsSessionId = previous }
    recoveryServices.performBatchedPolicyUpdates {
      if let choice, !choice.options.isEmpty {
        recordModelChoice(choice, for: kind, isRecoveryVerification: true)
      }
      if case .fetched(let status) = outcome {
        onUsageSignal?(.quotaStatusUpdated(kind: kind, status: status))
      } else {
        for signal in conn.initialQuotaSignals(for: kind, committing: false) {
          onUsageSignal?(signal)
        }
      }
    }
    return choice
  }

  enum QuotaFetchOutcome: Sendable {
    case fetched(HarnessACPQuotaStatus)
    case unsupported
    case failed
  }

  nonisolated static func fetchQuotaStatus(
    _ conn: HarnessACPConnection, timeout: TimeInterval
  ) async -> QuotaFetchOutcome {
    await withTaskGroup(of: QuotaFetchOutcome.self) { group in
      group.addTask {
        do {
          return .fetched(try await conn.fetchQuotaStatus())
        } catch HarnessACPError.rpcError(_, let code, _, _) where code == -32601 {
          return .unsupported
        } catch {
          return .failed
        }
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(timeout))
        return .failed
      }
      let first = await group.next() ?? .failed
      group.cancelAll()
      return first
    }
  }

  func waitForApprovalPolicySwitchToFinish() async {
    guard isApprovalPolicySwitching else { return }
    await withCheckedContinuation { continuation in
      approvalPolicySwitchWaiters.append(continuation)
    }
  }

  func resumeApprovalPolicySwitchWaiters() {
    resumeStricteningPermissionWaiters()
    guard !approvalPolicySwitchWaiters.isEmpty else { return }
    let waiters = approvalPolicySwitchWaiters
    approvalPolicySwitchWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }
}
