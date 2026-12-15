import Foundation

extension HarnessSession {
  func runTurn() async {
    guard let host, let conn = connection, !stopped, !host.isClosing else { return }
    let batch = inbox
    inbox.removeAll()
    guard !batch.isEmpty else { return }

    let deliveries = batch.map(\.delivery)
    let turnState = HarnessTurnState()
    turn = turnState
    emitEffect(transcript.startTurn())
    appendCommitted(.delivered(items: deliveries.map(HarnessDeliveredItem.init(from:))))
    host.onSessionStateChanged(self)

    let promptText = HarnessMessages.formatTurnPrompt(deliveries)
    let token = connectionToken
    let result: HarnessTurnResult

    do {
      let stopReason = try await conn.prompt(promptText)
      result = Self.turnResult(
        for: stopReason,
        cancelled: turnState.cancelled,
        forcedFailureReason: turnState.forcedFailureReason
      )
    } catch {
      if let cause = turnState.cancelled {
        result = .cancelled(cause)
      } else if let forcedFailure = turnState.forcedFailureReason {
        result = .failed(forcedFailure)
      } else if case HarnessACPError.processExited(let reason) = error {
        if isRoot, token == connectionToken, !stopped, !host.isClosing, reason.cause != .requested {
          // `turn != nil` のまま呼ぶことで同期整理が 1 件の `cancelled(exit)` を確定できる。
          host.onTopSessionExited(reason)
          turn = nil
          return
        }
        result = .failed(reason.description)
      } else {
        result = .failed(Self.describeError(error))
      }
    }

    if host.isClosing {
      turn = nil
      return
    }
    let closeTools: Bool
    if case .completed = result { closeTools = false } else { closeTools = true }
    emitEffect(transcript.endTurn(closeRunningTools: closeTools))
    turn = nil
    host.onSessionTurnEnded(self, result: result)
    host.onSessionStateChanged(self)
  }

  func releaseConnection(exited: Bool) async {
    guard await detachAndCloseConnection() else { return }
    finalizeConnectionRelease(exited: exited)
  }

  func detachAndCloseConnection() async -> Bool {
    guard let conn = connection else {
      process = .none
      return false
    }
    let server = mcpServer
    connection = nil
    mcpServer = nil
    connectionToken &+= 1
    process = .closing
    await closeConnection(conn, server: server)
    return true
  }

  func finalizeConnectionRelease(exited: Bool) {
    process = .none
    if let host, !host.isClosing {
      emitEffect(transcript.closeRunning())
      transcript.resetConnectionToolTracking()
      appendCommitted(.released(exited: exited))
      host.onSessionStateChanged(self)
    } else {
      transcript.resetConnectionToolTracking()
    }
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
    emitEffect(transcript.apply(update, kind: kind, exposedTools: currentExposedTools))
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

  private static func turnResult(
    for stopReason: HarnessACPStopReason,
    cancelled: HarnessCancelCause?,
    forcedFailureReason: String?
  ) -> HarnessTurnResult {
    if let cancelled { return .cancelled(cancelled) }
    if let forcedFailureReason { return .failed(forcedFailureReason) }
    switch stopReason {
    case .endTurn: return .completed
    case .cancelled, .maxTokens, .maxTurnRequests, .refusal:
      return .failed("ターンが終了しました（stopReason: \(stopReason.rawValue)）。")
    }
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
    while let host, appliedApprovalRevision != host.approvalPolicyRevision {
      guard !stopped, !host.isClosing, !host.isApprovalPolicySwitching, !isModelSwitching,
        process == .ready, let conn = connection, !conn.hasExited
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
        if case .failure(HarnessACPError.processExited(let reason)) = result,
          isRoot, reason.cause != .requested
        {
          host.onTopSessionExited(reason)
        }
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
      process == .ready, connection != nil
    else { return false }
    return true
  }

  private func handlePreTurnApprovalSyncError(
    _ error: Error,
    host: HarnessSessionHost,
    policy: HarnessApprovalPolicy,
    requestedMode: String?
  ) async {
    if case HarnessACPError.processExited(let reason) = error {
      if isRoot, reason.cause != .requested {
        host.onTopSessionExited(reason)
        return
      }
      if !isRoot {
        await releaseConnection(exited: true)
        return
      }
    }
    if !isRoot, case HarnessACPError.connectionClosed = error {
      await releaseConnection(exited: connection?.hasExited ?? false)
      return
    }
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
    if isRoot {
      let pending = nonNoticeInboxDeliveries()
      inbox.removeAll()
      if !pending.isEmpty {
        appendCommitted(.undelivered(items: pending))
      }
      host.onSessionTurnEnded(self, result: .failed(reason))
      host.onSessionStateChanged(self)
    } else {
      _ = scrubInboxForSubtreeQuiesce()
      host.onChildApprovalPolicySyncFailed(self, reason: reason)
      await releaseConnection(exited: false)
    }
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
