import Foundation

extension HarnessSession {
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
    appendCommitted(.delivered(items: deliveries.map(HarnessDeliveredItem.init(from:))))
    host.onSessionStateChanged(self)

    let promptText = HarnessMessages.formatTurnPrompt(deliveries)
    let token = connectionToken
    let result: HarnessTurnResult

    do {
      let stopReason = try await conn.prompt(promptText)
      let agyExhaustion = await verifyAgyQuotaWarningIfNeeded(
        stopReason: stopReason, turnState: turnState, token: token)
      result = turnResult(
        for: stopReason, turnState: turnState, agyExhaustion: agyExhaustion, host: host)
    } catch {
      guard let resolved = resolveTurnError(error, turnState: turnState, token: token, host: host)
      else {
        turn = nil
        activityStartedAt = nil
        return
      }
      result = resolved
    }

    if host.isClosing {
      turn = nil
      activityStartedAt = nil
      return
    }
    let closeTools: Bool
    if case .completed = result { closeTools = false } else { closeTools = true }
    emitEffect(transcript.endTurn(closeRunningTools: closeTools), emitsLiveProgress: false)
    turn = nil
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

  func makeACPEvents(token: UInt64) -> HarnessACPEvents {
    HarnessACPEvents(
      onUpdate: { [weak self] update in
        MainActor.assumeIsolated {
          self?.handleUpdate(update, token: token)
        }
      },
      onPermission: { [weak self] request in
        guard let self else { return .cancelled }
        return await self.handlePermission(request, token: token)
      },
      onExit: { [weak self] reason in
        MainActor.assumeIsolated {
          self?.handleExit(reason, token: token)
        }
      },
      onQuotaStatusUpdate: { [weak self] status in
        MainActor.assumeIsolated {
          self?.handleQuotaStatusUpdate(status, token: token)
        }
      }
    )
  }

  func isActiveConnection(token: UInt64) -> Bool {
    token == connectionToken && !openCancelled && !stopped
  }

  private func handleUpdate(_ update: HarnessACPSessionUpdate, token: UInt64) {
    guard isActiveConnection(token: token), let host, !host.isClosing else { return }
    if case .configOptionUpdate(let options) = update {
      let choice = Self.resolveModelChoice(from: options)
      latestModelChoice = choice
      if let current = choice?.currentValue { currentModel = current }
      host.onSessionConfigUpdated(self, modelChoice: choice)
      return
    }
    if case .usageUpdate(let usage) = update {
      applyUsageUpdate(usage, host: host)
      return
    }
    if case .agentMessageChunk(let chunk) = update {
      trackAgyQuotaWarning(chunk)
    }
    emitEffect(
      transcript.apply(update, kind: kind, excludedTools: currentTranscriptExcludedTools))
  }

  private func handlePermission(
    _ request: HarnessACPPermissionRequest,
    token: UInt64
  ) async -> HarnessACPPermissionOutcome {
    guard isActiveConnection(token: token), let host, !host.isClosing, acceptsTools,
      !Task.isCancelled
    else {
      return .cancelled
    }
    return await host.handlePermission(request, for: self)
  }

  private func handleExit(_ reason: HarnessACPExitReason, token: UInt64) {
    guard isActiveConnection(token: token), let host, !host.isClosing else { return }
    if isRoot {
      if reason.cause != .requested {
        host.onTopSessionExited(reason)
      }
      return
    }
    reconcile()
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

  var hasContinuousActivity: Bool {
    if isConnecting || turn != nil { return true }
    if !stopped, opening || hasStartingInbox { return true }
    return !waits.isEmpty && !waits.contains(where: Self.isUserWait) && !waits.contains(.parent)
  }

  func syncActivityStartedAt(now: Date) {
    if hasContinuousActivity {
      if activityStartedAt == nil {
        activityStartedAt = now
      }
    } else {
      activityStartedAt = nil
    }
  }

  func livePhase(hasPermission: Bool) -> HarnessLivePhase {
    switch state(hasPermission: hasPermission) {
    case .connecting:
      return .connecting
    case .working:
      return transcript.activeWorkingPhase
    case .waitingChild:
      return .waitingChild
    case .done:
      return .completed
    case .idle:
      if case .outcome(.completed) = transcript.lastBoundary() {
        return .completed
      }
      return .idle
    case .permission, .waitingUser, .waitingParent, .cancelled, .failed:
      return .idle
    }
  }

  func liveProgress(hasPermission: Bool) -> HarnessSessionLiveProgress {
    let phase = livePhase(hasPermission: hasPermission)
    let tool = phase == .runningTool ? transcript.activeToolDetail : nil
    let turnStartedAt = effectiveTurnStartedAt(phase: phase)
    return HarnessSessionLiveProgress(
      sessionId: id,
      phase: phase,
      tool: tool,
      turnStartedAt: turnStartedAt
    )
  }

  func liveThoughtExcerpt(hasPermission: Bool) -> String? {
    guard livePhase(hasPermission: hasPermission) == .thinking else { return nil }
    return transcript.activeThoughtExcerpt
  }

  private func effectiveTurnStartedAt(phase: HarnessLivePhase) -> Date? {
    guard phase.tracksElapsedTime, hasContinuousActivity else { return nil }
    return activityStartedAt ?? turn?.startedAt
  }

  func waitForPreTurnApprovalSyncToFinish() async {
    guard isPreTurnApprovalSyncing else { return }
    await withCheckedContinuation { continuation in
      preTurnApprovalSyncWaiters.append(continuation)
    }
  }

  private func finishPreTurnApprovalSync() {
    isPreTurnApprovalSyncing = false
    guard !preTurnApprovalSyncWaiters.isEmpty else { return }
    let waiters = preTurnApprovalSyncWaiters
    preTurnApprovalSyncWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  private func runPreTurnApprovalSyncRPC(
    conn: HarnessACPConnection,
    preferred: [String]
  ) async -> Result<HarnessACPModeApplyOutcome?, Error> {
    isPreTurnApprovalSyncing = true
    defer { finishPreTurnApprovalSync() }
    do {
      return .success(try await conn.applyApprovalMode(preferredModes: preferred))
    } catch {
      return .failure(error)
    }
  }

  /// ターン開始直前に承認ポリシー世代のずれを収束させる。失敗時は旧モードのままターンへ進まない。
  func syncApprovalPolicyBeforeTurnIfNeeded() async -> Bool {
    while !isRoot, let host, appliedApprovalRevision != host.approvalPolicyRevision {
      guard !stopped, !host.isClosing, !host.isApprovalPolicySwitching, !isModelSwitching,
        hasStartingInbox, process == .ready, let conn = connection, !conn.hasExited
      else { return false }
      let targetPolicy = host.approvalPolicy
      let targetRevision = host.approvalPolicyRevision
      let token = connectionToken
      let preferred = kind.preferredACPModes(for: targetPolicy)
      let result = await runPreTurnApprovalSyncRPC(conn: conn, preferred: preferred)
      guard !stopped, !host.isClosing, connection === conn, connectionToken == token else {
        return false
      }
      if host.isApprovalPolicySwitching || host.approvalPolicyRevision != targetRevision {
        return false
      }
      switch result {
      case .success(let outcome):
        appliedApprovalRevision = targetRevision
        if let fallback = Self.makeApprovalFallbackEntry(outcome, policy: targetPolicy) {
          appendCommitted(.approvalPolicy(fallback))
        }
      case .failure(let error):
        await handlePreTurnApprovalSyncError(
          error, host: host, policy: targetPolicy, requestedMode: preferred.first)
        return false
      }
    }
    guard let host, !stopped, !host.isClosing, !host.isApprovalPolicySwitching, !isModelSwitching,
      !isHandoffInProgress, hasStartingInbox, process == .ready, connection != nil
    else { return false }
    return true
  }

  private func handlePreTurnApprovalSyncError(
    _ error: Error,
    host: HarnessSessionHost,
    policy: HarnessApprovalPolicy,
    requestedMode: String?
  ) async {
    if case HarnessACPError.processExited = error {
      await releaseConnection(exited: true)
      return
    }
    if case HarnessACPError.connectionClosed = error {
      await releaseConnection(exited: connection?.hasExited ?? false)
      return
    }
    let hadStarting = hasStartingInbox
    let reason = HarnessTextSanitizer.sanitizeErrorMessage(
      Self.describeError(error),
      fallback: "承認ポリシー「\(policy.jaLabel)」を適用できませんでした。"
    )
    appendCommitted(
      .approvalPolicy(
        HarnessApprovalPolicyEntry(
          result: .rejected,
          policy: policy,
          requestedMode: requestedMode,
          appliedMode: nil,
          error: reason
        )
      )
    )
    if hadStarting {
      _ = scrubInboxForSubtreeQuiesce()
      host.onChildApprovalPolicySyncFailed(self, reason: reason)
    }
    await releaseConnection(exited: false)
  }

  static func makeApprovalPolicyDowngradeEntry(
    _ downgrade: HarnessACPApprovalPolicyDowngrade,
    from originalPolicy: HarnessApprovalPolicy
  ) -> HarnessApprovalPolicyEntry {
    let fromLabel = originalPolicy.jaLabel
    let toLabel = downgrade.policy.jaLabel
    let applied = downgrade.appliedMode
    let base =
      "保存済み承認ポリシー「\(fromLabel)」を適用できなかったため、「\(toLabel)」（モード「\(applied)」）へ降格して再開しました"
    let errorText: String
    if let detail = downgrade.detail, !detail.isEmpty {
      errorText = "\(base)（\(detail)）。"
    } else {
      errorText = "\(base)。"
    }
    return HarnessApprovalPolicyEntry(
      result: .fallback,
      policy: downgrade.policy,
      requestedMode: downgrade.requestedMode,
      appliedMode: downgrade.appliedMode,
      error: errorText
    )
  }

  static func makeApprovalFallbackEntry(
    _ outcome: HarnessACPModeApplyOutcome?,
    policy: HarnessApprovalPolicy
  ) -> HarnessApprovalPolicyEntry? {
    guard case .fallback(let requested, let actual, let reason) = outcome else { return nil }
    return HarnessApprovalPolicyEntry(
      result: .fallback,
      policy: policy,
      requestedMode: requested,
      appliedMode: actual,
      error: formatApprovalModeFallbackReason(
        policy: policy, requested: requested, actual: actual, reason: reason)
    )
  }

  static func formatApprovalModeFallbackReason(
    policy: HarnessApprovalPolicy,
    requested: String,
    actual: String,
    reason: HarnessACPModeFallbackReason
  ) -> String {
    let prefix = "承認ポリシー「\(policy.jaLabel)」の優先モード「\(requested)」"
    switch reason {
    case .notInOptions:
      return "\(prefix)は選択肢に存在しないため、「\(actual)」へフォールバックしました。"
    case .valueMismatch(let returned):
      let returnedText = returned.map { "「\($0)」" } ?? "未設定"
      return "\(prefix)は確定値が一致しなかったため（応答: \(returnedText)）、「\(actual)」へフォールバックしました。"
    case .rejected(let detail):
      return "\(prefix)の適用が拒否されたため、「\(actual)」へフォールバックしました（\(detail)）。"
    }
  }

  private static func resolveModelChoice(
    from options: [HarnessACPConfigOption]
  ) -> HarnessModelChoice? {
    guard let option = options.first(where: { $0.category == "model" }) else { return nil }
    return HarnessModelChoice(
      configId: option.id,
      currentValue: option.currentValue,
      options: option.options
    )
  }
}
