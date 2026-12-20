import Foundation

/// 配信済みターンの実行（上限到達時の自動引き継ぎで同じ論理ターンを続ける）。
extension HarnessSession {
  /// 受信箱を 1 回だけ配信して論理ターンを始める（`.delivered` はここでだけ記録する）。
  func runTurn() async {
    guard let host, let conn = connection, !stopped, !host.isClosing else { return }
    let batch = inbox
    inbox.removeAll()
    guard !batch.isEmpty else { return }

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
    appendCommitted(.delivered(items: deliveries.map(HarnessDeliveredItem.init(from:))))
    if isRoot { emitUserPromptSubmitHooks(deliveries, host: host) }
    host.onSessionStateChanged(self)

    let budget = ActiveTurnBudget(
      originalDeliveries: deliveries, turnStartCommittedCount: turnStartCommittedCount,
      startedAt: startedAt, startedUptime: turnState.startedUptime, hasProgress: false)
    await executeDeliveredTurn(
      budget, prompt: HarnessMessages.formatTurnPrompt(deliveries), turnState: turnState)
    // ターンが終わった後に、そのターンのツール呼び出しの待機（モデル候補の取得など）を残さない。
    cancelPendingTurnWork()
  }

  /// 利用者の入力（通常の入力・`/<スキル>`）だけを対象にする。
  private func emitUserPromptSubmitHooks(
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

  /// 回復待ちから再開した配信済みターンを、`.delivered` を記録し直さずに続ける。
  func resumeDeliveredTurn(_ budget: ActiveTurnBudget, prompt: String) async {
    guard let host, let conn = connection, !stopped, !host.isClosing else { return }
    let turnState = HarnessTurnState(
      startedApprovalMode: conn.confirmedApprovalMode,
      startedAt: budget.startedAt,
      startedUptime: budget.startedUptime
    )
    turn = turnState
    syncActivityStartedAt(now: host.now())
    host.onSessionStateChanged(self)
    await executeDeliveredTurn(budget, prompt: prompt, turnState: turnState)
    cancelPendingTurnWork()
  }

  /// 同じ論理ターンを引き継ぎ先で続けるターン状態（接続が使えなければ `nil`）。
  private func continuedTurnState(_ budget: ActiveTurnBudget) -> HarnessTurnState? {
    guard let conn = connection, process == .ready, !stopped else { return nil }
    return HarnessTurnState(
      startedApprovalMode: conn.confirmedApprovalMode,
      startedAt: budget.startedAt,
      startedUptime: budget.startedUptime
    )
  }

  /// プロンプトを送り、上限到達なら自動引き継ぎの結果に従って同じ論理ターンを続けるか止める。
  private func executeDeliveredTurn(
    _ initialBudget: ActiveTurnBudget,
    prompt initialPrompt: String,
    turnState initialTurnState: HarnessTurnState
  ) async {
    guard let host else { return }
    var budget = initialBudget
    var prompt = initialPrompt
    var turnState = initialTurnState
    while true {
      guard let result = await promptOnce(prompt, turnState: turnState, host: host),
        !host.isClosing
      else {
        turn = nil
        activityStartedAt = nil
        return
      }
      let closeTools: Bool
      if case .completed = result { closeTools = false } else { closeTools = true }
      emitEffect(transcript.endTurn(closeRunningTools: closeTools), emitsLiveProgress: false)
      guard case .failed(let failure) = result, case .quotaExceeded = failure.kind else {
        finishTurn(result, host: host)
        return
      }
      // `agy` の裏取り済み超過は取り直した利用枠が既に反映済み。
      if case .quotaExceeded(let detail) = failure.kind, detail.source == .acpError {
        host.onSessionUsageSignal(
          .quotaExceeded(kind: kind, model: currentModel, detail: detail))
      }
      budget.hasProgress =
        budget.hasProgress || transcript.hasProgress(since: budget.turnStartCommittedCount)
      let handling = await host.handleTurnQuotaExceeded(self, failure: failure, budget: budget)
      if closeTurnStoppedDuringAutoFallback(turnState, host: host) { return }
      switch handling {
      case .continuePrompt(let next):
        guard let continued = continuedTurnState(budget) else {
          finishTurn(result, host: host)
          return
        }
        prompt = next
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

  /// 自動引き継ぎを待つ間に会話の終了・中断・隔離の強制失敗が起きていれば、ターンを閉じて `true` を返す。
  private func closeTurnStoppedDuringAutoFallback(
    _ turnState: HarnessTurnState, host: HarnessSessionHost
  ) -> Bool {
    if host.isClosing {
      turn = nil
      activityStartedAt = nil
      return true
    }
    if let cause = turnState.cancelled {
      recoveryWait = nil
      finishTurn(.cancelled(cause), host: host)
      return true
    }
    if let forcedFailure = turnState.forcedFailureReason {
      finishTurn(.failed(.general(forcedFailure)), host: host)
      return true
    }
    return false
  }

  /// 1 回のプロンプト送信。親の計画外終了で会話全体を閉じたときは `nil`。
  private func promptOnce(
    _ prompt: String,
    turnState: HarnessTurnState,
    host: HarnessSessionHost
  ) async -> HarnessTurnResult? {
    guard let conn = connection else {
      return .failed(.general(HarnessMessages.turnConnectionLostError))
    }
    let token = connectionToken
    do {
      let stopReason = try await conn.prompt(prompt)
      let agyExhaustion = await verifyAgyQuotaWarningIfNeeded(
        stopReason: stopReason, turnState: turnState, token: token)
      if case .exhausted = agyExhaustion {
        trimAgyQuotaWarning()
      }
      return turnResult(
        for: stopReason, turnState: turnState, agyExhaustion: agyExhaustion, host: host)
    } catch {
      return resolveTurnError(error, turnState: turnState, token: token, host: host)
    }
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
    if let cause = turnState.cancelled { return .cancelled(cause) }
    if let forcedFailure = turnState.forcedFailureReason { return .failed(.general(forcedFailure)) }
    if case HarnessACPError.processExited(let reason) = error {
      if isRoot, token == connectionToken, !stopped, !host.isClosing, reason.cause != .requested {
        // `turn != nil` のまま呼ぶことで同期整理が 1 件の `cancelled(exit)` を確定できる。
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
    agyExhaustion: HarnessAgyExhaustionVerification?,
    host: HarnessSessionHost
  ) -> HarnessTurnResult {
    if let cancelled = turnState.cancelled { return .cancelled(cancelled) }
    if let forcedFailure = turnState.forcedFailureReason { return .failed(.general(forcedFailure)) }
    if let failure = agyExhaustion.flatMap(Self.agyQuotaExceededFailure) {
      return .failed(failure)
    }
    switch stopReason {
    case .endTurn:
      let elapsed = max(0, host.monotonicNow() - turnState.startedUptime)
      let durationMs = elapsed.isFinite ? Int((elapsed * 1000).rounded()) : 0
      let meta = HarnessTurnMeta(kind: kind, model: currentModel, durationMs: durationMs)
      return .completed(meta)
    case .cancelled, .maxTokens, .maxTurnRequests, .refusal:
      return .failed(.general("ターンが終了しました（stopReason: \(stopReason.rawValue)）。"))
    }
  }
}
