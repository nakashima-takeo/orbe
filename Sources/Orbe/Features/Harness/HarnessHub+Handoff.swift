import Foundation

struct SessionHandoffSpec {
  let session: HarnessSession
  let targetKind: HarnessAgentKind
  let initialModel: String?
  let initialModelMode: HarnessACPInitialModelMode
  let trigger: HarnessHandoffTrigger
  let reasonMeta: HarnessHandoffReasonMeta?
  let contextEntryLimit: Int?
  let inProgressTurnHint: Bool
  let recoveryGeneration: UInt64?
  let quotaVerifier: HarnessQuotaVerifier?
}

enum SessionHandoffOutcome: Equatable {
  case switched(kind: HarnessAgentKind, model: String?)
  case notSelected
  case aborted
  case rejected(String)
}

extension HarnessHub {
  private struct HandoffAttempt {
    let spec: SessionHandoffSpec
    let oldConn: HarnessACPConnection?
    let oldToken: UInt64
    let fromKind: HarnessAgentKind
    let fromModel: String?
  }

  private static func cliLabel(_ session: HarnessSession) -> String {
    session.isRoot ? "親 CLI" : "子セッション \(session.id) の CLI"
  }

  private static func handoffCancelledMessage(_ session: HarnessSession) -> String {
    "\(cliLabel(session)) の切り替えを中断しました。"
  }

  func handoffRoot(
    to targetKind: HarnessAgentKind,
    model selection: HarnessHandoffModelSelection,
    origin: HarnessModelSwitchOrigin
  ) async -> HarnessParentHandoffResult {
    let root = rootSession
    guard !Task.isCancelled else { return .rejected(Self.handoffCancelledMessage(root)) }
    guard !closing else { return .rejected(HarnessParentHandoffBlocker.closing.message) }
    guard targetKind != root.kind else {
      return .rejected("親セッションはすでに \(targetKind.rawValue) で接続しています。")
    }
    if let blocker = parentHandoffBlocker { return .rejected(blocker.message) }
    guard root.connection != nil else {
      return .rejected(HarnessParentHandoffBlocker.notReady.message)
    }
    let initialModel: String?
    let initialModelMode: HarnessACPInitialModelMode
    switch selection {
    case .explicit(let raw):
      guard HarnessIdentifier.isValidModelName(raw) else {
        let safe =
          HarnessTextSanitizer.sanitizeOptionalTitle(
            raw, limit: HarnessTextSanitizer.defaultTitleLimit)
          ?? "（空）"
        return .rejected("モデル「\(safe)」は指定できない形式です。")
      }
      (initialModel, initialModelMode) = (raw, .required)
    case .cliDefault:
      (initialModel, initialModelMode) = (nil, .fallbackToCurrent)
    }

    pauseRecoveryWaitForManualSwitch(root)
    let outcome = await executeSessionHandoff(
      SessionHandoffSpec(
        session: root, targetKind: targetKind, initialModel: initialModel,
        initialModelMode: initialModelMode, trigger: .manual, reasonMeta: nil,
        contextEntryLimit: nil, inProgressTurnHint: false, recoveryGeneration: nil,
        quotaVerifier: nil))
    switch outcome {
    case .switched(let kind, let model):
      if origin == .manual {
        switch selection {
        case .explicit: onManualModelSelection?(kind, model)
        case .cliDefault: onManualModelSelection?(kind, nil)
        }
      }
      return .switched(kind: kind, model: model)
    case .notSelected, .aborted:
      resumePausedRecoveryWait(root)
      return .rejected(Self.handoffCancelledMessage(root))
    case .rejected(let reason):
      resumePausedRecoveryWait(root)
      return .rejected(reason)
    }
  }

  func executeSessionHandoff(_ spec: SessionHandoffSpec) async -> SessionHandoffOutcome {
    let session = spec.session
    guard !closing, !session.stopped else {
      return .rejected(HarnessParentHandoffBlocker.closing.message)
    }
    let attempt = HandoffAttempt(
      spec: spec, oldConn: session.connection, oldToken: session.connectionToken,
      fromKind: session.kind, fromModel: session.currentModel)
    let task = session.beginHandoffConnection(
      host: self,
      request: .init(
        targetKind: spec.targetKind, initialModel: spec.initialModel,
        initialModelMode: spec.initialModelMode,
        extractContext: { self.extractHandoffContext(for: spec) }))
    setUnreadCompletion(false)
    notify(.sessionsChanged)

    let outcome: Result<HarnessSession.EstablishedHandoff, Error>
    do {
      outcome = .success(
        try await withTaskCancellationHandler {
          try await task.value
        } onCancel: {
          task.cancel()
        })
    } catch {
      outcome = .failure(error)
    }
    return await finishHandoff(attempt, outcome: outcome)
  }

  private func extractHandoffContext(for spec: SessionHandoffSpec) -> HarnessHandoffContext? {
    let session = spec.session
    guard !session.isRoot || isMaterialized || writtenCounts[session.id] != nil else { return nil }
    var source = handoffSource(
      for: session, fromKind: session.kind, fromModel: session.currentModel)
    source.targetEntryLimit = spec.contextEntryLimit
    source.inProgressTurnHint = spec.inProgressTurnHint
    return HarnessHandoffContext.extract(source)
  }

  private func handoffSource(
    for session: HarnessSession, fromKind: HarnessAgentKind, fromModel: String?
  ) -> HarnessHandoffContext.Source {
    HarnessHandoffContext.Source(
      target: session, subtreeSessions: [session] + collectDescendants(of: session.id),
      cwd: cwd, contextProvider: contextProvider, fromKind: fromKind, fromModel: fromModel)
  }

  func lastHandoffBlock(for session: HarnessSession) -> String? {
    let entries = session.transcript.committed
    for (index, entry) in entries.enumerated().reversed() {
      guard case .parentHandoff(let handoff) = entry else { continue }
      var source = handoffSource(
        for: session, fromKind: handoff.fromKind, fromModel: handoff.fromModel)
      source.targetEntryLimit = index
      return HarnessHandoffContext.extract(source).promptBlock
    }
    return nil
  }

  private func finishHandoff(
    _ attempt: HandoffAttempt,
    outcome: Result<HarnessSession.EstablishedHandoff, Error>
  ) async -> SessionHandoffOutcome {
    let session = attempt.spec.session
    switch outcome {
    case .success(let established):
      guard canCommitHandoff(attempt, established: established) else {
        await session.abandonHandoff(established)
        return settleRejectedHandoff(attempt, reason: Self.handoffCancelledMessage(session))
      }
      if let quotaVerifier = attempt.spec.quotaVerifier {
        let result = await quotaVerifier.verify(established.connection)
        guard result == .verified else {
          await session.abandonHandoff(established)
          notify(.sessionsChanged)
          return result == .aborted ? .aborted : .notSelected
        }
        guard canCommitHandoff(attempt, established: established) else {
          await session.abandonHandoff(established)
          return settleRejectedHandoff(attempt, reason: Self.handoffCancelledMessage(session))
        }
      }
      return commitHandoff(attempt, established: established)
    case .failure(let error):
      session.clearInFlightHandoff()
      let reason =
        error is CancellationError
        ? Self.handoffCancelledMessage(session)
        : HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error), fallback: "\(Self.cliLabel(session)) の起動に失敗しました。")
      return settleRejectedHandoff(attempt, reason: reason)
    }
  }

  private func canCommitHandoff(
    _ attempt: HandoffAttempt,
    established: HarnessSession.EstablishedHandoff
  ) -> Bool {
    let session = attempt.spec.session
    guard let inFlight = session.inFlightHandoff,
      inFlight.token == established.prepared.token
    else {
      return false
    }
    return !Task.isCancelled && !closing && !session.stopped && !inFlight.cancelledByInterrupt
      && session.connection === attempt.oldConn && session.connectionToken == attempt.oldToken
      && attempt.oldConn?.hasExited != true && !established.connection.hasExited
      && approvalPolicyRevision == established.prepared.approvalPolicyRevision
      && attempt.spec.quotaVerifier?.isCurrent() != false
      && attempt.spec.recoveryGeneration.map { session.recoveryWait?.generation == $0 } ?? true
  }

  private func commitHandoff(
    _ attempt: HandoffAttempt,
    established: HarnessSession.EstablishedHandoff
  ) -> SessionHandoffOutcome {
    let session = attempt.spec.session
    let newConn = established.connection
    let committed = withDatabaseBatch {
      let committed = session.commitHandoff(
        newConn, replacing: attempt.oldConn, prepared: established.prepared)
      guard let context = established.prepared.context else {
        session.replaceUnmaterializedHistory(with: committed)
        settleRecoveryWaitAfterManualSwitch(session)
        return committed
      }
      session.transcript.resetToolTrackingForHandoff()
      var boundary = HarnessParentHandoffEntry(
        fromKind: attempt.fromKind,
        fromModel: attempt.fromModel,
        toKind: session.kind,
        toModel: session.currentModel,
        recentTurnCount: context.recentTurnCount,
        changedFiles: context.changedFiles,
        totalChangedFileCount: context.totalChangedFileCount,
        resumableChildren: context.resumableChildren,
        totalResumableChildCount: context.totalResumableChildCount
      ).withReason(trigger: attempt.spec.trigger, meta: attempt.spec.reasonMeta)
      boundary.excludedMCPServers = committed.connected.excludedMCPServers
      session.appendCommitted(.parentHandoff(boundary))
      if let approvalFallback = committed.approvalFallback {
        session.appendCommitted(.approvalPolicy(approvalFallback))
      }
      if let modelFallback = committed.modelFallback {
        session.appendCommitted(.model(modelFallback))
      }
      settleRecoveryWaitAfterManualSwitch(session)
      return committed
    }
    recordModelChoice(committed.choice, for: session.kind)
    recordOpeningEffort(of: session)
    if attempt.fromKind == .claude { onQuotaModelHintsSourceChanged?() }
    recordAvailableCommands(of: session)
    notify(.contextUsageChanged(sessionId: session.id, usage: nil))
    if newConn.info.supportsQuota {
      onUsageSignal?(.quotaCapableSessionConnected(kind: session.kind))
    }
    notify(.sessionsChanged)
    session.reconcile()
    return .switched(kind: session.kind, model: session.currentModel)
  }

  private func settleRejectedHandoff(
    _ attempt: HandoffAttempt,
    reason: String
  ) -> SessionHandoffOutcome {
    let session = attempt.spec.session
    if closing || session.stopped {
      return .rejected(HarnessParentHandoffBlocker.closing.message)
    }
    if session.isRoot, let oldConn = attempt.oldConn, session.connection === oldConn,
      oldConn.hasExited
    {
      let exit =
        oldConn.ioQueue.sync { oldConn.exitReason }
        ?? HarnessACPExitReason(cause: nil, exitCode: nil, signal: nil, stderrTail: "")
      if exit.cause != .requested {
        onTopSessionExited(exit)
        return .rejected(HarnessParentHandoffBlocker.closing.message)
      }
    }
    notify(.sessionsChanged)
    session.reconcile()
    if attempt.spec.quotaVerifier?.isCurrent() == false { return .aborted }
    return .rejected(reason)
  }
}
