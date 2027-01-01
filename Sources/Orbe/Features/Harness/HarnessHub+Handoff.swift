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
      pendingAgyRetry = nil
      reevaluateRootExhaustedStopState()
      if origin == .manual {
        switch selection {
        case .explicit: onManualModelSelection?(kind, model)
        case .cliDefault: onManualModelSelection?(kind, nil)
        }
        recordExplicitAgyRetry()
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
    let fromKind = session.kind
    let fromModel = session.currentModel
    let replacement = ConnectionReplacementSpec(
      session: session,
      request: .init(
        purpose: .handoff, targetKind: spec.targetKind, opening: .new,
        initialModel: spec.initialModel, initialModelMode: spec.initialModelMode,
        effortScene: .newSession(nil),
        extractContext: { self.extractHandoffContext(for: spec) }),
      recoveryGeneration: spec.recoveryGeneration, quotaVerifier: spec.quotaVerifier)
    do {
      try await replaceConnection(replacement) { committed, context in
        self.recordHandoff(
          spec, from: (fromKind, fromModel), committed: committed, context: context)
      }
      return .switched(kind: session.kind, model: session.currentModel)
    } catch {
      switch error {
      case .closing: return .rejected(HarnessParentHandoffBlocker.closing.message)
      case .cancelled, .conflicted: return .rejected(Self.handoffCancelledMessage(session))
      case .notSelected: return .notSelected
      case .aborted: return .aborted
      case .launchFailed(let error):
        return .rejected(
          HarnessTextSanitizer.sanitizeErrorMessage(
            HarnessSession.describeError(error),
            fallback: "\(Self.cliLabel(session)) の起動に失敗しました。"))
      }
    }
  }

  private func recordHandoff(
    _ spec: SessionHandoffSpec, from source: (kind: HarnessAgentKind, model: String?),
    committed: HarnessSession.CommittedReplacement, context: HarnessHandoffContext?
  ) {
    let session = spec.session
    guard let context else {
      session.replaceUnmaterializedHistory(with: committed)
      settleRecoveryWaitAfterManualSwitch(session)
      return
    }
    session.transcript.resetToolTrackingForHandoff()
    var boundary = HarnessParentHandoffEntry(
      fromKind: source.kind,
      fromModel: source.model,
      toKind: session.kind,
      toModel: session.currentModel,
      recentTurnCount: context.recentTurnCount,
      changedFiles: context.changedFiles,
      totalChangedFileCount: context.totalChangedFileCount,
      resumableChildren: context.resumableChildren,
      totalResumableChildCount: context.totalResumableChildCount
    ).withReason(trigger: spec.trigger, meta: spec.reasonMeta)
    boundary.excludedMCPServers = committed.connected.excludedMCPServers
    session.appendCommitted(.parentHandoff(boundary))
    session.appendFallbacks(of: committed)
    settleRecoveryWaitAfterManualSwitch(session)
  }

  private func extractHandoffContext(for spec: SessionHandoffSpec) -> HarnessHandoffContext? {
    let session = spec.session
    guard !session.isRoot || isMaterialized || writtenCounts[session.id] != nil else { return nil }
    var source = handoffSource(
      of: subtreeHistories(of: session), fromKind: session.kind, fromModel: session.currentModel)
    source.targetEntryLimit = spec.contextEntryLimit
    source.inProgressTurnHint = spec.inProgressTurnHint
    return HarnessHandoffContext.extract(source)
  }

  func subtreeHistories(of session: HarnessSession) -> [HarnessSessionHistory] {
    ([session] + collectDescendants(of: session.id)).map(\.history)
  }

  private func handoffSource(
    of subtree: [HarnessSessionHistory], fromKind: HarnessAgentKind, fromModel: String?
  ) -> HarnessHandoffContext.Source {
    HarnessHandoffContext.Source(
      target: subtree[0], subtreeSessions: subtree, cwd: cwd, contextProvider: contextProvider,
      fromKind: fromKind, fromModel: fromModel)
  }

  func lastHandoffBlock(for session: HarnessSession) -> String? {
    lastHandoffContext(of: subtreeHistories(of: session))?.promptBlock
  }

  func lastHandoffContext(of subtree: [HarnessSessionHistory]) -> HarnessHandoffContext? {
    for (index, entry) in subtree[0].entries.enumerated().reversed() {
      guard case .parentHandoff(let handoff) = entry else { continue }
      var source = handoffSource(
        of: subtree, fromKind: handoff.fromKind, fromModel: handoff.fromModel)
      source.targetEntryLimit = index
      return HarnessHandoffContext.extract(source)
    }
    return nil
  }
}
