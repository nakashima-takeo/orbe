import Foundation

extension HarnessHub {
  static func start(_ options: HarnessHubOptions) async throws -> HarnessHub {
    let hub = try makeNew(options)
    try await hub.startRootSession()
    return hub
  }

  static func resume(
    saved: HarnessSavedConversation,
    options: HarnessHubResumeOptions
  ) async throws -> HarnessHub {
    let hub = try makeResumed(saved: saved, options: options)
    try await hub.openResumedRootSession()
    return hub
  }

  /// 指定 ID は正規大文字 UUID へ正規化し、未指定なら新規採番する。
  static func newConversationId(_ raw: String?) throws -> String {
    guard let raw else { return UUID().uuidString }
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(raw) else {
      throw HarnessHubError.invalidConversationId(raw)
    }
    return canonical
  }

  static func makeNew(_ options: HarnessHubOptions) throws -> HarnessHub {
    let conversationId = try newConversationId(options.conversationId)
    let rootPath = options.workspaceRootPath ?? options.cwd
    guard !rootPath.isEmpty else {
      throw HarnessHubError.invalidWorkspaceRootPath
    }
    let now = Date()
    let metadata = Metadata(
      conversationId: conversationId,
      cwd: options.cwd,
      workspaceId: options.workspaceId,
      workspaceRootPath: rootPath,
      title: "",
      createdAt: now,
      updatedAt: now,
      isMaterialized: false,
      recorderAttached: options.store != nil,
      sessionSeq: 1,
      approvalPolicy: options.approvalPolicy
    )
    let runtime = RuntimeDependencies(
      adapterLauncher: options.adapterLauncher,
      contextProvider: options.contextProvider ?? HarnessEmptyContextProvider(),
      store: options.store,
      relayBinaryPath: options.relayBinaryPath,
      processTiming: options.processTiming,
      cancelGrace: options.cancelGrace,
      onModelChoiceUpdated: options.onModelChoiceUpdated,
      onFatal: options.onFatal,
      onUsageSignal: options.onUsageSignal
    )
    let hub = HarnessHub(metadata: metadata, runtime: runtime)
    let initialModel = options.model
    let initialModelMode: HarnessACPInitialModelMode =
      options.model != nil ? .required : .fallbackToCurrent
    let root = HarnessSession(
      config: .init(
        id: "s1",
        seq: 1,
        kind: options.kind,
        parent: nil,
        roleIdentity: nil,
        requestedInitialModel: initialModel,
        requestedInitialModelMode: initialModelMode,
        restoredModel: nil,
        restoredAgentSessionId: nil,
        restoredEntries: [],
        initialRoleDefinition: nil
      ),
      host: hub
    )
    hub.registerSession(root)
    hub.syncLiveProgressBaseline()
    return hub
  }

  /// 構造のみを検証し、過去子の役割存在・有効性は検証しない。
  static func makeResumed(
    saved: HarnessSavedConversation,
    options: HarnessHubResumeOptions
  ) throws -> HarnessHub {
    try validateSavedConversation(saved)
    let (maxSessionSeq, maxQuestionSeq) = computeRestoredSequences(saved.sessions)
    let metadata = Metadata(
      conversationId: saved.id,
      cwd: saved.cwd,
      workspaceId: saved.workspaceId,
      workspaceRootPath: saved.workspaceRootPath,
      title: saved.title,
      createdAt: saved.createdAt,
      updatedAt: saved.updatedAt,
      isMaterialized: true,
      recorderAttached: false,
      sessionSeq: maxSessionSeq,
      approvalPolicy: saved.approvalPolicy
    )
    let runtime = RuntimeDependencies(
      adapterLauncher: options.adapterLauncher,
      contextProvider: options.contextProvider ?? HarnessEmptyContextProvider(),
      store: options.store,
      relayBinaryPath: options.relayBinaryPath,
      processTiming: options.processTiming,
      cancelGrace: options.cancelGrace,
      onModelChoiceUpdated: options.onModelChoiceUpdated,
      onFatal: options.onFatal,
      onUsageSignal: options.onUsageSignal
    )
    let hub = HarnessHub(metadata: metadata, runtime: runtime)
    hub.inquiryQueue.restoreQuestionSequence(maxQuestionSeq)

    for savedSession in saved.sessions {
      let parent = savedSession.parentId.flatMap { hub.sessionById[$0] }
      let roleIdentity = makeRoleIdentity(role: savedSession.role, source: savedSession.roleSource)
      let restoredModel =
        savedSession.parentId == nil ? (options.model ?? savedSession.model) : savedSession.model
      let session = HarnessSession(
        config: .init(
          id: savedSession.id,
          seq: savedSession.seq,
          kind: savedSession.kind,
          parent: parent,
          roleIdentity: roleIdentity,
          requestedInitialModel: nil,
          requestedInitialModelMode: .fallbackToCurrent,
          restoredModel: restoredModel,
          restoredAgentSessionId: savedSession.agentSessionId,
          restoredEntries: savedSession.entries,
          initialRoleDefinition: nil
        ),
        host: hub
      )
      hub.writtenCounts[savedSession.id] = savedSession.entries.count
      hub.registerSession(session)
      applyResumeRecovery(to: session)
    }
    hub.syncLiveProgressBaseline()
    return hub
  }

  func startRootSession() async throws {
    try await rootSession.open()
    guard !closing else { throw HarnessHubError.hubClosed }
    markConnectionEstablished()
  }

  func openResumedRootSession() async throws {
    try await rootSession.open()
    guard !closing else { throw HarnessHubError.hubClosed }
    markConnectionEstablished()
    recorderAttached = store != nil
    pendingClearClosure = true
    flushDatabaseIfReady()
    notify(.sessionsChanged)
  }

  func setModel(_ value: String, origin: HarnessModelSwitchOrigin) async -> HarnessSetModelResult {
    guard !closing else { return .rejected("会話は終了しています。") }
    let root = rootSession
    guard !root.isModelSwitching, !root.isHandoffInProgress else {
      return rejectModel(requested: value, reason: "モデル切替を実行中のため切り替えられません。")
    }
    guard !isApprovalPolicySwitching else {
      return rejectModel(requested: value, reason: "承認ポリシーの切替を実行中のためモデルを切り替えられません。")
    }
    guard root.process == .ready, let conn = root.connection else {
      return rejectModel(
        requested: value, reason: "親セッションが接続完了状態ではないためモデルを切り替えられません。")
    }
    guard root.turn == nil, !root.hasStartingInbox else {
      return rejectModel(
        requested: value, reason: "親セッションのターン進行中または開始待ち中はモデルを切り替えられません。")
    }
    guard let choice = root.currentModelChoice,
      choice.options.contains(where: { $0.value == value })
    else {
      let safeValue =
        HarnessTextSanitizer.sanitizeOptionalTitle(
          value, limit: HarnessTextSanitizer.defaultTitleLimit) ?? "（空）"
      return rejectModel(requested: value, reason: "モデル「\(safeValue)」は現在の選択肢に存在しません。")
    }

    let context = ModelSwitchContext(
      conn: conn, token: root.connectionToken, requested: value, choice: choice, origin: origin)
    root.isModelSwitching = true
    notify(.sessionsChanged)
    do {
      let actual = try await conn.setModel(value)
      return finishModelSwitch(context: context, outcome: .success(actual))
    } catch {
      return finishModelSwitch(context: context, outcome: .failure(error))
    }
  }

  private struct ModelSwitchContext {
    let conn: HarnessACPConnection
    let token: UInt64
    let requested: String
    let choice: HarnessModelChoice
    let origin: HarnessModelSwitchOrigin
  }

  private func finishModelSwitch(
    context: ModelSwitchContext,
    outcome: Result<String, Error>
  ) -> HarnessSetModelResult {
    let root = rootSession
    root.isModelSwitching = false
    guard !closing, root.connection === context.conn, root.connectionToken == context.token else {
      if !closing { notify(.sessionsChanged) }
      root.reconcile()
      return .rejected("会話は終了しています。")
    }
    switch outcome {
    case .success(let actual):
      let updatedChoice = HarnessModelChoice(
        configId: context.choice.configId,
        currentValue: actual,
        options: context.conn.modelChoice()?.options ?? context.choice.options
      )
      withDatabaseBatch {
        root.applyModelSwitch(actual: actual, choice: updatedChoice)
        root.appendCommitted(
          .model(
            HarnessModelEntry(
              result: .switched, requested: context.requested, current: actual,
              options: updatedChoice.options, error: nil
            )))
      }
      recordModelChoice(updatedChoice, for: root.kind)
      if context.origin == .manual { onManualModelSelection?(root.kind, actual) }
      notify(.sessionsChanged)
      root.reconcile()
      return .switched(actual)
    case .failure(let error):
      if case HarnessACPError.processExited(let reason) = error, reason.cause != .requested {
        onTopSessionExited(reason)
        return .rejected("会話は終了しています。")
      }
      let reason = HarnessTextSanitizer.sanitizeErrorMessage(
        HarnessSession.describeError(error),
        fallback: "モデルの切り替えに失敗しました。"
      )
      let result = rejectModel(requested: context.requested, reason: reason)
      root.reconcile()
      return result
    }
  }

  private func rejectModel(requested: String, reason: String) -> HarnessSetModelResult {
    recordModelRejection(requested: requested, reason: reason)
    return .rejected(reason)
  }

  private func recordModelRejection(requested: String, reason: String) {
    let root = rootSession
    let choice = root.currentModelChoice
    root.appendCommitted(
      .model(
        HarnessModelEntry(
          result: .rejected,
          requested: requested,
          current: root.currentModel ?? choice?.currentValue,
          options: choice?.options ?? [],
          error: reason
        )
      )
    )
    notify(.sessionsChanged)
  }

  private static func makeRoleIdentity(
    role: String?,
    source: HarnessRoleSource?
  ) -> HarnessRoleIdentity? {
    guard let role, let source else { return nil }
    return HarnessRoleIdentity(name: role, source: source)
  }

  private static func validateSavedConversation(_ saved: HarnessSavedConversation) throws {
    guard HarnessConversationPersistence.isCanonicalUUID(saved.id) else {
      throw HarnessHubError.invalidSavedConversation(
        "会話 ID が正規大文字 UUID ではありません: \(saved.id)"
      )
    }
    guard !saved.workspaceRootPath.isEmpty else {
      throw HarnessHubError.invalidSavedConversation("workspace_root_path が空です。")
    }
    guard let first = saved.sessions.first else {
      throw HarnessHubError.invalidSavedConversation("セッションが空です。")
    }
    guard first.id == "s1", first.parentId == nil, first.role == nil, first.roleSource == nil,
      !first.agentSessionId.isEmpty, first.seq >= 1
    else {
      throw HarnessHubError.invalidSavedConversation("先頭セッションが不正です。")
    }

    var seenIds: Set<String> = [first.id]
    var previousSeq = first.seq
    for session in saved.sessions.dropFirst() {
      guard session.seq > previousSeq else {
        throw HarnessHubError.invalidSavedConversation(
          "セッション seq が厳密昇順ではありません: \(session.id)"
        )
      }
      previousSeq = session.seq
      guard let parentId = session.parentId, seenIds.contains(parentId) else {
        throw HarnessHubError.invalidSavedConversation(
          "親セッションが前方に存在しません: \(session.id)"
        )
      }
      guard !session.id.isEmpty, seenIds.insert(session.id).inserted else {
        throw HarnessHubError.invalidSavedConversation(
          "セッション ID が重複または空です: \(session.id)"
        )
      }
      guard let role = session.role, !role.isEmpty, session.roleSource != nil else {
        throw HarnessHubError.invalidSavedConversation(
          "子セッションの役割情報が欠落しています: \(session.id)"
        )
      }
      guard !session.agentSessionId.isEmpty else {
        throw HarnessHubError.invalidSavedConversation(
          "agentSessionId が空です: \(session.id)"
        )
      }
    }
  }

  private static func computeRestoredSequences(
    _ sessions: [HarnessSavedSession]
  ) -> (sessionSeq: Int, questionSeq: Int) {
    var maxSession = 1
    var maxQuestion = 0
    for session in sessions {
      maxSession = max(maxSession, session.seq)
      if let parsed = parsePrefixedNumber(session.id, prefix: "s") {
        maxSession = max(maxSession, parsed)
      }
      for entry in session.entries {
        switch entry {
        case .agentStarted(let started):
          if let parsed = parsePrefixedNumber(started.child, prefix: "s") {
            maxSession = max(maxSession, parsed)
          }
        case .askUserAccepted(let questionId, _):
          if let parsed = parsePrefixedNumber(questionId, prefix: "q") {
            maxQuestion = max(maxQuestion, parsed)
          }
        default:
          break
        }
      }
    }
    return (maxSession, maxQuestion)
  }

  private static func applyResumeRecovery(to session: HarnessSession) {
    if session.transcript.endsInsideTurn() {
      _ = session.transcript.add(.cancelled(cause: .exit, waits: []))
    } else if !session.transcript.hasUndeliveredAfterLastBoundary(),
      let boundary = session.transcript.lastBoundary()
    {
      switch boundary {
      case .outcome(.completed(let waits, _, _, _)) where !waits.isEmpty:
        _ = session.transcript.add(.cancelled(cause: .exit, waits: waits))
      case .outcome(.failed(_, let waits)) where !waits.isEmpty:
        _ = session.transcript.add(.cancelled(cause: .exit, waits: waits))
      default:
        break
      }
    }

    for delivery in session.transcript.trailingUndelivered() {
      session.enqueueRestored(delivery: delivery)
    }

    if let boundary = session.transcript.lastBoundary() {
      switch boundary {
      case .cancelled(let cause, _), .outcome(.cancelled(let cause)):
        session.enqueueRestored(delivery: HarnessMessages.notice(cause: cause))
      default:
        break
      }
    }
  }

  private static func parsePrefixedNumber(_ raw: String, prefix: Character) -> Int? {
    guard raw.first == prefix else { return nil }
    let rest = raw.dropFirst()
    guard !rest.isEmpty, rest.allSatisfy(\.isASCII), rest.allSatisfy(\.isNumber) else { return nil }
    return Int(rest)
  }
}
