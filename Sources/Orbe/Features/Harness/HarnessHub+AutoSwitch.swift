import Foundation

struct HarnessAutoSwitchTarget {
  let candidate: HarnessFallbackCandidate
  let trigger: HarnessHandoffTrigger
  let meta: HarnessHandoffReasonMeta
  let budget: ActiveTurnBudget?
  let recoveryGeneration: UInt64?
  let verifyQuota: HarnessQuotaVerifier?
}

extension HarnessHub {
  typealias AutoSwitchTarget = HarnessAutoSwitchTarget

  func switchSession(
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
        verifyQuota: target.verifyQuota)
      switch await executeSessionHandoff(spec) {
      case .switched: return .switched
      case .quotaStillExhausted: return .quotaStillExhausted
      case .rejected(let reason): return .failed(reason)
      }
    }
    if session.process == .ready, session.connection != nil {
      return await executeAutoModelSwitch(
        session, model: candidate.model, trigger: target.trigger)
    }
    let modelOverride = candidate.model == session.currentModel ? nil : candidate.model
    let result = await session.attemptResumeConnection(
      modelOverride: modelOverride, verifyQuota: target.verifyQuota)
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
      withDatabaseBatch {
        session.applyModelSwitch(actual: actual, choice: updated)
        session.appendCommitted(
          .model(
            HarnessModelEntry(
              result: .switched, requested: model, current: actual, options: updated.options,
              error: nil, trigger: trigger)))
      }
      recordModelChoice(updated, for: session.kind)
      notify(.sessionsChanged)
      return .switched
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
    recoveryGeneration: UInt64? = nil,
    requiresPlan: Bool
  ) -> HarnessQuotaVerifier {
    { [weak self, weak session] conn in
      guard let self, let session, !self.closing else { return false }
      guard conn.info.supportsQuota else { return true }
      switch await Self.fetchQuotaStatus(
        conn, timeout: self.recoveryServices.timing.claudeQuotaVerifyTimeout)
      {
      case .unsupported:
        return true
      case .failed:
        return false
      case .fetched(let status):
        guard !self.closing, !session.stopped,
          recoveryGeneration.map({ session.recoveryWait?.generation == $0 }) ?? true
        else { return false }
        let connChoice = conn.modelChoice()
        if let connChoice, !connChoice.options.isEmpty {
          if candidate.kind == .claude {
            session.fallbackCycle.verifiedClaudeChoice = connChoice
          }
          self.withSuppressedModelOptions(forSessionId: session.id) {
            self.recordModelChoice(connChoice, for: candidate.kind)
          }
        }
        self.onUsageSignal?(.quotaStatusUpdated(kind: candidate.kind, status: status))
        guard let launch = self.fallbackLaunchContextProvider?() else { return true }
        let policy =
          candidate.kind == .claude
          ? launch.policy.overridingClaudeChoice(connChoice) : launch.policy
        let evaluation = HarnessFallbackEvaluator.evaluate(
          kind: candidate.kind, model: candidate.model, policy: policy)
        return evaluation.isUsable || (!requiresPlan && evaluation.canFallbackToOverage)
      }
    }
  }

  private func withSuppressedModelOptions(
    forSessionId sessionId: String,
    _ body: () -> Void
  ) {
    let previous = suppressingModelOptionsSessionId
    suppressingModelOptionsSessionId = sessionId
    defer { suppressingModelOptionsSessionId = previous }
    body()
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
