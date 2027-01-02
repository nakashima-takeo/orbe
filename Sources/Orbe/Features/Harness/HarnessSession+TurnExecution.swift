import Foundation

extension HarnessSession {
  func runTurn() async {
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
    await executeDeliveredTurn(budget, continuation: nil, turnState: turnState)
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
    _ budget: ActiveTurnBudget, continuation: HarnessMessages.TurnContinuation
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
    continuation initialContinuation: HarnessMessages.TurnContinuation?,
    turnState initialTurnState: HarnessTurnState
  ) async {
    guard let host else { return }
    var budget = initialBudget
    var continuation = initialContinuation
    var turnState = initialTurnState
    while true {
      guard
        let result = await promptOnce(
          budget, continuation: continuation, turnState: turnState, host: host),
        !host.isClosing
      else {
        turn = nil
        activityStartedAt = nil
        return
      }
      budget.steeredDeliveries += turnState.steeredDeliveries
      let isHandingOff = turnState.isHandingOff
      let closeTools: Bool
      if case .completed = result, !isHandingOff { closeTools = false } else { closeTools = true }
      emitEffect(transcript.endTurn(closeRunningTools: closeTools), emitsLiveProgress: false)
      reportExceededQuota(result, host: host)
      budget.hasProgress =
        budget.hasProgress || transcript.hasProgress(since: budget.turnStartCommittedCount)
      let handling: HarnessTurnHandling
      if isHandingOff {
        handling = await host.handOffTurn(self, budget: budget)
      } else if case .failed(let failure) = result, case .quotaExceeded = failure.kind {
        handling = await host.handleTurnQuotaExceeded(self, failure: failure, budget: budget)
      } else {
        handling = .finish(result)
      }
      if closeStoppedTurn(turnState, host: host) { return }
      let unhandledResult: HarnessTurnResult =
        isHandingOff ? .failed(.general(HarnessMessages.turnConnectionLostError)) : result
      switch handling {
      case .continueTurn(let next):
        guard let continued = continuedTurnState(budget) else {
          finishTurn(unhandledResult, host: host)
          return
        }
        budget.steeredDeliveries += deliverHandedOffInputs()
        continuation = next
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
        finishTurn(unhandledResult, host: host)
        return
      }
    }
  }

  private func reportExceededQuota(_ result: HarnessTurnResult, host: HarnessSessionHost) {
    guard case .failed(let failure) = result, case .quotaExceeded(let detail) = failure.kind,
      detail.source == .acpError
    else { return }
    let hints =
      kind == .claude
      ? currentModelChoice.flatMap {
        $0.options.isEmpty ? nil : HarnessQuotaModelHints(claudeChoice: $0)
      }
      : nil
    host.onSessionUsageSignal(
      .quotaExceeded(kind: kind, model: currentModel, sessionModelHints: hints, detail: detail))
  }

  private func closeStoppedTurn(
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
    continuation: HarnessMessages.TurnContinuation?,
    turnState: HarnessTurnState,
    host: HarnessSessionHost
  ) async -> HarnessTurnResult? {
    guard let conn = connection else {
      return .failed(.general(HarnessMessages.turnConnectionLostError))
    }
    let token = connectionToken
    let prompt = HarnessMessages.turnPrompt(
      budget, continuation: continuation, cliCommands: cliCommands,
      mcpNames: mcpConnectionNames)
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
    deferSteeringToNextTurn()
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
