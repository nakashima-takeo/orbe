import Foundation

extension HarnessSession {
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
    guard isActiveConnection(token: token), connection != nil, process == .ready,
      let host, !host.isClosing
    else { return }
    if case .configOptionUpdate(let options) = update {
      guard configChange != .model else { return }
      applyModelChoiceUpdate(Self.resolveModelChoice(from: options), host: host)
      return
    }
    if case .availableCommandsUpdate = update {
      host.onSessionCommandsUpdated(self)
      return
    }
    if case .usageUpdate(let usage) = update {
      applyUsageUpdate(usage, host: host)
      return
    }
    if case .agentMessageChunk(let chunk) = update {
      trackAgyQuotaWarning(chunk)
    }
    let effect = transcript.apply(
      update, kind: kind, excludedTools: currentTranscriptExcludedTools)
    emitEffect(effect)
    emitPostToolUseHooks(effect.completedTools, host: host)
  }

  func applyReportedConfig(of conn: HarnessACPConnection) {
    guard let host else { return }
    let reported = conn.reportedConfig()
    if desiredEffort != nil, let effort = reported.effort, let model = reported.model,
      model != currentModel
    {
      setDesiredEffort(effort.value)
    }
    applyModelChoiceUpdate(conn.modelChoice(), host: host)
  }

  private func applyModelChoiceUpdate(_ choice: HarnessModelChoice?, host: HarnessSessionHost) {
    guard let choice else {
      latestModelChoice = nil
      host.onSessionConfigUpdated(self, modelChoice: nil)
      return
    }
    let validCurrent =
      HarnessIdentifier.isValidModelName(choice.currentValue) ? choice.currentValue : nil
    guard validCurrent != nil || !choice.options.isEmpty else { return }
    if let validCurrent { currentModel = validCurrent }
    let merged: HarnessModelChoice
    if let existing = latestModelChoice {
      merged = existing.applying(validCurrent ?? existing.currentValue, response: choice)
    } else {
      merged = HarnessModelChoice(
        configId: choice.configId, currentValue: validCurrent ?? currentModel ?? "",
        options: choice.options)
    }
    latestModelChoice = merged
    host.onSessionConfigUpdated(self, modelChoice: merged)
  }

  private func emitPostToolUseHooks(
    _ completed: [HarnessTranscript.CompletedTool], host: HarnessSessionHost
  ) {
    for tool in completed {
      guard
        !kind.isToolOfServer(
          tool.call, server: HarnessMCPServer.serverName,
          toolNames: HarnessMCPToolRegistry.allToolNames),
        let status = HarnessHookToolStatus(entryStatus: tool.entry.status)
      else { continue }
      host.emitHook(
        .postToolUse(
          HarnessHookToolPayload(call: tool.call, kind: kind, title: tool.entry.title),
          status: status, result: HarnessHookToolResult(tool)),
        for: self)
    }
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

  var hasContinuousActivity: Bool {
    if isConnecting || turn != nil { return true }
    if !stopped, opening || hasStartingInbox || hasPendingTurnContinuation || recoveryWait != nil {
      return true
    }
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
    case .waitingRecovery:
      return .waitingRecovery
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

  func syncApprovalPolicyBeforeTurnIfNeeded() async -> Bool {
    while !isRoot, let host, appliedApprovalRevision != host.approvalPolicyRevision {
      guard !stopped, !host.isClosing, !host.isApprovalPolicySwitching, configChange == nil,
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
    guard let host, !stopped, !host.isClosing, !host.isApprovalPolicySwitching, configChange == nil,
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
