import Foundation

extension HarnessSession {
  func runTurn(agyManualRetry: HarnessAgyManualRetry? = nil) async {
    guard let host, let conn = connection, !stopped, !host.isClosing else { return }
    let (batch, rest) = inboxSplitForNextTurn()
    guard !batch.isEmpty else { return }
    inbox = rest

    let deliveries = batch.map(\.delivery)
    let startedAt = host.now()
    let turnState = HarnessTurnState(
      startedApprovalMode: conn.confirmedApprovalMode,
      startedAt: startedAt,
      startedUptime: host.monotonicNow()
    )
    turn = turnState
    syncActivityStartedAt(now: startedAt)
    emitEffect(transcript.startTurn(), emitsLiveProgress: false)
    let turnStartCommittedCount = transcript.committed.count
    appendCommitted(
      .delivered(items: deliveries.map(HarnessDeliveredItem.init(from:)), effort: effortRecord))
    if isRoot { emitUserPromptSubmitHooks(deliveries, host: host) }
    host.onSessionStateChanged(self)

    let budget = ActiveTurnBudget(
      originalDeliveries: deliveries, turnStartCommittedCount: turnStartCommittedCount,
      startedAt: startedAt, startedUptime: turnState.startedUptime, hasProgress: false)
    await executeDeliveredTurn(
      budget, continuation: nil, turnState: turnState, agyManualRetry: agyManualRetry)
    cancelPendingTurnWork()
  }

  func emitUserPromptSubmitHooks(
    _ deliveries: [HarnessDelivery], host: HarnessSessionHost
  ) {
    for delivery in deliveries {
      switch delivery.kind {
      case .human:
        host.emitHook(.userPromptSubmit(prompt: delivery.text, skill: nil), for: self)
      case .skill:
        host.emitHook(
          .userPromptSubmit(
            prompt: delivery.shown, skill: HarnessMessages.skillName(ofHumanSkill: delivery)),
          for: self)
      case .childDone, .childFailed, .childQuestion, .fromParent, .userAnswer, .notice:
        continue
      }
    }
  }

  func resumeDeliveredTurn(
    _ budget: ActiveTurnBudget, continuation: HarnessMessages.AutoFallbackContinuation
  ) async {
    guard let host, let conn = connection, !stopped, !host.isClosing else { return }
    let turnState = HarnessTurnState(
      startedApprovalMode: conn.confirmedApprovalMode,
      startedAt: budget.startedAt,
      startedUptime: budget.startedUptime
    )
    turn = turnState
    syncActivityStartedAt(now: host.now())
    host.onSessionStateChanged(self)
    await executeDeliveredTurn(budget, continuation: continuation, turnState: turnState)
    cancelPendingTurnWork()
  }

  private func continuedTurnState(_ budget: ActiveTurnBudget) -> HarnessTurnState? {
    guard let conn = connection, process == .ready, !stopped else { return nil }
    return HarnessTurnState(
      startedApprovalMode: conn.confirmedApprovalMode,
      startedAt: budget.startedAt,
      startedUptime: budget.startedUptime
    )
  }

  private func executeDeliveredTurn(
    _ initialBudget: ActiveTurnBudget,
    continuation initialContinuation: HarnessMessages.AutoFallbackContinuation?,
    turnState initialTurnState: HarnessTurnState,
    agyManualRetry initialRetry: HarnessAgyManualRetry? = nil
  ) async {
    guard let host else { return }
    var budget = initialBudget
    var continuation = initialContinuation
    var turnState = initialTurnState
    var agyManualRetry = initialRetry
    while true {
      if continuation != nil, kind == .agy,
        let reason = host.unavailableContinuationReason(self, budget: budget)
      {
        switch await resolvePreDeliveryContinuation(
          &budget, reason: reason, turnState: &turnState, continuation: &continuation, host: host)
        {
        case .proceed: break
        case .retryLoop: continue
        case .stopTurn: return
        }
      }
      let retry = agyManualRetry
      agyManualRetry = nil
      guard
        let (result, handling) = await deliver(
          &budget, continuation: continuation, turnState: turnState, agyManualRetry: retry,
          host: host)
      else {
        turn = nil
        activityStartedAt = nil
        return
      }
      if closeTurnStoppedDuringAutoFallback(turnState, host: host) { return }
      switch handling {
      case .continueTurn:
        guard let continued = continuedTurnState(budget) else {
          finishTurn(result, host: host)
          return
        }
        continuation = .switched
        turnState = continued
        turn = continued
        host.onSessionStateChanged(self)
      case .suspended:
        turn = nil
        host.onSessionStateChanged(self)
        return
      case .finish(let finalResult):
        finishTurn(finalResult, host: host)
        return
      case .notApplicable:
        finishTurn(result, host: host)
        return
      }
    }
  }

  private enum PreDeliveryStep {
    case proceed
    case retryLoop
    case stopTurn
  }

  private func resolvePreDeliveryContinuation(
    _ budget: inout ActiveTurnBudget,
    reason: HarnessAutoFallbackReason,
    turnState: inout HarnessTurnState,
    continuation: inout HarnessMessages.AutoFallbackContinuation?,
    host: any HarnessSessionHost
  ) async -> PreDeliveryStep {
    let handling = await host.continueDeliveredTurn(self, budget: &budget, reason: reason)
    if closeTurnStoppedDuringAutoFallback(turnState, host: host) { return .stopTurn }
    switch handling {
    case .continueTurn:
      guard let continued = continuedTurnState(budget) else {
        finishTurn(.failed(.general(HarnessMessages.turnConnectionLostError)), host: host)
        return .stopTurn
      }
      continuation = .switched
      turnState = continued
      turn = continued
      host.onSessionStateChanged(self)
      return .retryLoop
    case .suspended:
      turn = nil
      host.onSessionStateChanged(self)
      return .stopTurn
    case .finish(let finalResult):
      finishTurn(finalResult, host: host)
      return .stopTurn
    case .notApplicable:
      guard !stopped else {
        turn = nil
        activityStartedAt = nil
        return .stopTurn
      }
      guard continuedTurnState(budget) != nil else {
        finishTurn(.failed(.general(HarnessMessages.turnConnectionLostError)), host: host)
        return .stopTurn
      }
      return .proceed
    }
  }

  private func deliver(
    _ budget: inout ActiveTurnBudget, continuation: HarnessMessages.AutoFallbackContinuation?,
    turnState: HarnessTurnState, agyManualRetry: HarnessAgyManualRetry?,
    host: HarnessSessionHost
  ) async -> (HarnessTurnResult, HarnessTurnQuotaHandling)? {
    let agyAdapter = kind == .agy ? connection?.adapterCommand : nil
    guard
      let result = await promptOnce(
        budget, continuation: continuation, turnState: turnState, host: host),
      !host.isClosing
    else {
      return nil
    }
    if case .completed(let meta) = result, let retry = agyManualRetry, retry.adapter == agyAdapter,
      retry.matches(meta.model)
    {
      host.onSessionUsageSignal(.agyRetrySucceeded(retry, completedModel: meta.model))
    }
    budget.handoffTokenAtLastPrompt = lastHandoffToken
    budget.steeredDeliveries += turnState.steeredDeliveries
    let closeTools: Bool
    if case .completed = result { closeTools = false } else { closeTools = true }
    emitEffect(transcript.endTurn(closeRunningTools: closeTools), emitsLiveProgress: false)
    guard case .failed(let failure) = result, case .quotaExceeded = failure.kind else {
      return (result, .notApplicable)
    }
    var recordOutcome: HarnessUsageStore.RuntimeQuotaRecordOutcome?
    if case .quotaExceeded(let detail) = failure.kind, detail.source == .acpError {
      recordOutcome = host.onSessionQuotaExceededSignal(
        quotaExceededSignal(detail, agyAdapter: agyAdapter))
    }
    budget.hasProgress =
      budget.hasProgress || transcript.hasProgress(since: budget.turnStartCommittedCount)
    return (
      result,
      await host.handleTurnQuotaExceeded(
        self, failure: failure, recordOutcome: recordOutcome, budget: &budget)
    )
  }

  private func closeTurnStoppedDuringAutoFallback(
    _ turnState: HarnessTurnState, host: HarnessSessionHost
  ) -> Bool {
    if host.isClosing {
      turn = nil
      activityStartedAt = nil
      return true
    }
    if let cause = turnState.cancelled {
      finishTurn(.cancelled(cause), host: host)
      return true
    }
    if let forcedFailure = turnState.forcedFailureReason {
      finishTurn(.failed(.general(forcedFailure)), host: host)
      return true
    }
    return false
  }

  private func promptOnce(
    _ budget: ActiveTurnBudget,
    continuation: HarnessMessages.AutoFallbackContinuation?,
    turnState: HarnessTurnState,
    host: HarnessSessionHost
  ) async -> HarnessTurnResult? {
    guard let conn = connection else {
      return .failed(.general(HarnessMessages.turnConnectionLostError))
    }
    let token = connectionToken
    let prompt = HarnessMessages.turnPrompt(
      budget, continuation: continuation, handoffToken: lastHandoffToken,
      cliCommands: cliCommands, mcpNames: mcpConnectionNames)
    do {
      let stopReason: HarnessACPStopReason
      do {
        stopReason = try await conn.prompt(prompt)
      } catch {
        await closeSteering(of: turnState)
        throw error
      }
      let reported = conn.reportedConfig()
      await closeSteering(of: turnState)
      let agyExhaustion = await verifyAgyQuotaWarningIfNeeded(
        stopReason: stopReason, turnState: turnState, token: token)
      if case .exhausted = agyExhaustion {
        trimAgyQuotaWarning()
      }
      return turnResult(
        for: stopReason, turnState: turnState, reported: reported, agyExhaustion: agyExhaustion,
        host: host)
    } catch {
      return resolveTurnError(error, turnState: turnState, token: token, host: host)
    }
  }

  private func stoppedResult(_ turnState: HarnessTurnState) -> HarnessTurnResult? {
    if let cause = turnState.cancelled { return .cancelled(cause) }
    return turnState.forcedFailureReason.map { .failed(.general($0)) }
  }

  private func finishTurn(_ result: HarnessTurnResult, host: HarnessSessionHost) {
    turn = nil
    fallbackCycle = FallbackCycleLedger()
    if waits.isEmpty {
      activityStartedAt = (!stopped && hasStartingInbox) ? host.now() : nil
    }
    host.onSessionTurnEnded(self, result: result)
    host.onSessionStateChanged(self)
  }

  private func resolveTurnError(
    _ error: Error,
    turnState: HarnessTurnState,
    token: UInt64,
    host: HarnessSessionHost
  ) -> HarnessTurnResult? {
    if let result = stoppedResult(turnState) { return result }
    if case HarnessACPError.processExited(let reason) = error {
      if isRoot, token == connectionToken, !stopped, !host.isClosing, reason.cause != .requested {
        host.onTopSessionExited(reason)
        return nil
      }
      return .failed(.general(reason.description))
    }
    return .failed(Self.quotaExceededFailure(from: error) ?? .general(Self.describeError(error)))
  }

  private func turnResult(
    for stopReason: HarnessACPStopReason,
    turnState: HarnessTurnState,
    reported: HarnessReportedConfig,
    agyExhaustion: HarnessAgyExhaustionVerification?,
    host: HarnessSessionHost
  ) -> HarnessTurnResult {
    if let result = stoppedResult(turnState) { return result }
    if let failure = agyExhaustion.flatMap(Self.agyQuotaExceededFailure) {
      return .failed(failure)
    }
    switch stopReason {
    case .endTurn:
      let elapsed = max(0, host.monotonicNow() - turnState.startedUptime)
      let durationMs = elapsed.isFinite ? Int((elapsed * 1000).rounded()) : 0
      let meta = HarnessTurnMeta(
        kind: kind, model: reported.model ?? currentModel,
        effort: reported.effort?.value, durationMs: durationMs)
      return .completed(meta)
    case .cancelled, .maxTokens, .maxTurnRequests, .refusal:
      return .failed(.general("ターンが終了しました（stopReason: \(stopReason.rawValue)）。"))
    }
  }
}
