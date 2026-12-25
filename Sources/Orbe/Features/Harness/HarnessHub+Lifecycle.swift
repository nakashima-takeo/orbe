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
      // ジョブの会話は、指示文を配信する前にもタブに開けるので、接続した時点で保存する。
      isMaterialized: options.origin == .job,
      recorderAttached: options.store != nil,
      sessionSeq: 1,
      approvalPolicy: options.approvalPolicy,
      origin: options.origin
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
      onUsageSignal: options.onUsageSignal,
      owner: options.owner,
      processRecorder: options.processRecorder
    )
    let hub = HarnessHub(metadata: metadata, runtime: runtime)
    let root = HarnessSession(
      config: .init(
        id: "s1",
        seq: 1,
        kind: options.kind,
        parent: nil,
        roleIdentity: options.role?.identity,
        requestedInitialModel: options.model,
        requestedInitialModelMode: options.initialModelMode,
        restoredModel: nil,
        restoredAgentSessionId: nil,
        restoredEntries: [],
        initialRoleDefinition: options.role,
        autoFallbackDisabled: options.autoFallbackDisabled
      ),
      host: hub
    )
    hub.registerSession(root)
    hub.syncLiveProgressBaseline()
    return hub
  }

  /// 構造のみを検証し、役割の存在・有効性は検証しない（親の役割は接続時に解決する）。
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
      approvalPolicy: options.approvalPolicy ?? saved.approvalPolicy,
      origin: saved.origin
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
      onUsageSignal: options.onUsageSignal,
      owner: options.owner,
      processRecorder: options.processRecorder
    )
    let hub = HarnessHub(metadata: metadata, runtime: runtime)
    hub.inquiryQueue.restoreQuestionSequence(maxQuestionSeq)

    for savedSession in saved.sessions {
      let roleIdentity = makeRoleIdentity(role: savedSession.role, source: savedSession.roleSource)
      let restoredModel =
        savedSession.parentId == nil ? (options.model ?? savedSession.model) : savedSession.model
      let modelMode = options.modelMode(of: savedSession)
      let session = HarnessSession(
        config: .init(
          id: savedSession.id,
          seq: savedSession.seq,
          kind: savedSession.kind,
          parent: savedSession.parentId.flatMap { hub.sessionById[$0] },
          roleIdentity: roleIdentity,
          requestedInitialModel: restoredModel,
          requestedInitialModelMode: modelMode,
          restoredModel: restoredModel,
          resumedModelMode: modelMode,
          restoredAgentSessionId: isUnprompted(savedSession) ? nil : savedSession.agentSessionId,
          restoredEntries: savedSession.entries,
          initialRoleDefinition: nil,
          autoFallbackDisabled: savedSession.autoFallbackDisabled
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

  /// 親の今の CLI が、まだ指示を受け取っていないか。受け取るまでは CLI に記録が無く、再開できない。
  private static func isUnprompted(_ session: HarnessSavedSession) -> Bool {
    guard session.parentId == nil else { return false }
    var hasHandedOff = false
    for entry in session.entries.reversed() {
      switch entry {
      case .delivered: return false
      case .parentHandoff(let handoff):
        if handoff.trigger == .manual { return true }
        hasHandedOff = true
      case .outcome, .cancelled:
        if hasHandedOff { return true }
      default: continue
      }
    }
    return true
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
    guard first.id == "s1", first.parentId == nil, !first.agentSessionId.isEmpty, first.seq >= 1
    else {
      throw HarnessHubError.invalidSavedConversation("先頭セッションが不正です。")
    }
    try saved.sessions.forEach(validateSavedRole)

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
      guard !session.agentSessionId.isEmpty else {
        throw HarnessHubError.invalidSavedConversation(
          "agentSessionId が空です: \(session.id)"
        )
      }
    }
  }

  private static func validateSavedRole(_ session: HarnessSavedSession) throws {
    guard (session.role == nil) == (session.roleSource == nil), session.role?.isEmpty != true
    else {
      throw HarnessHubError.invalidSavedConversation(
        "セッションの役割情報が不整合です: \(session.id)"
      )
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
      case .outcome(.failed(_, let waits, _)) where !waits.isEmpty:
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
