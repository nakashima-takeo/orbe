import Foundation

@MainActor
final class HarnessConversationStore {
  private(set) var database: HarnessConversationDatabase?
  private(set) var unavailableReason: String?
  let retention: HarnessConversationPersistence.Retention
  private(set) var modelCaches: [HarnessAgentKind: HarnessModelCacheRecord]
  private(set) var pendingComposerDrafts: [HarnessConversationScope: String?] = [:]
  private var cancelComposerDraftSave: (@Sendable () -> Void)?
  var cliCommands: [CLICommandsKey: [HarnessACPAvailableCommand]] = [:]
  var unsavedChanges: [String: UnsavedChanges] = [:]
  let clock: TimerClock
  var cancelSaveRetry: (@Sendable () -> Void)?
  var onFault: ((String) -> Void)?
  private var didNotifyFault = false

  var isAvailable: Bool { database != nil }

  init(
    opening: HarnessConversationPersistence.Opening,
    retention: HarnessConversationPersistence.Retention = .default,
    clock: TimerClock = .uptime,
    onFault: ((String) -> Void)? = nil
  ) {
    self.retention = retention
    self.clock = clock
    self.onFault = onFault
    switch opening {
    case .opened(let opened):
      self.database = opened.database
      self.unavailableReason = nil
      self.modelCaches = opened.modelCaches
    case .refused(let reason):
      self.database = nil
      self.unavailableReason = reason
      self.modelCaches = [:]
    }
  }

  static func open(
    folder: URL? = nil,
    retention: HarnessConversationPersistence.Retention = .default,
    pruneOnOpen: Bool = true,
    holding: Set<String> = [],
    onFault: ((String) -> Void)? = nil
  ) -> HarnessConversationStore {
    let opening = HarnessConversationPersistence.open(folder: folder)
    let store = HarnessConversationStore(opening: opening, retention: retention, onFault: onFault)
    if pruneOnOpen, store.isAvailable {
      _ = store.pruneClosedConversations(holding: holding)
      store.pruneOrphanedDraftData(holding: holding)
    }
    return store
  }

  func close() {
    flushPendingComposerDrafts()
    guard database != nil else { return }
    saveUnsaved()
    disconnect("database closed")
  }

  private func disconnect(_ reason: String) {
    database = nil
    unavailableReason = reason
    if !unsavedChanges.isEmpty {
      NSLog("%@", "[harness] changes to \(unsavedChanges.count) conversations are lost: \(reason)")
    }
    unsavedChanges = [:]
    cancelSaveRetry?()
    cancelSaveRetry = nil
    pendingComposerDrafts.removeAll()
    cancelComposerDraftTimer()
  }

  static let composerDraftSaveDelay: TimeInterval = 1.0

  func scheduleComposerDraftSave(_ text: String?, scope: HarnessConversationScope) {
    guard isAvailable else { return }
    pendingComposerDrafts.updateValue(text, forKey: scope)
    cancelComposerDraftSave?()
    let saveAt = clock.now() + Self.composerDraftSaveDelay
    cancelComposerDraftSave = clock.schedule(saveAt, .main) { [weak self] in
      MainActor.assumeIsolated { self?.flushPendingComposerDrafts() }
    }
  }

  func cancelComposerDraftTimer() {
    cancelComposerDraftSave?()
    cancelComposerDraftSave = nil
  }

  func removePendingComposerDraft(scope: HarnessConversationScope) {
    pendingComposerDrafts.removeValue(forKey: scope)
    if pendingComposerDrafts.isEmpty { cancelComposerDraftTimer() }
  }

  @discardableResult
  func syncConversation(_ batch: ConversationSyncBatch, isFinal: Bool = false) -> Bool {
    guard isAvailable else { return false }
    guard
      let canonicalId = HarnessConversationPersistence.canonicalUUIDString(batch.conversationId),
      let id = UUID(canonical: canonicalId),
      !batch.workspaceRootPath.isEmpty
    else {
      return false
    }
    let scope = HarnessConversationScope.conversation(id)
    if batch.clearClosure { unsavedChanges[canonicalId]?.closures = [] }
    let content: ConversationChange = {
      try Self.writeSyncBatch(batch, canonicalId: canonicalId, into: $0)
    }
    do {
      try save([canonicalId]) { database in
        try content(database)
        if let draft = pendingComposerDrafts[scope] {
          try database.replaceComposerDraft(draft, scope: scope)
        }
      }
      removePendingComposerDraft(scope: scope)
      return true
    } catch {
      NSLog("%@", "[harness] failed to sync conversation \(canonicalId): \(error)")
      return isFinal && hold(canonicalId) { $0.contents.append(content) }
    }
  }

  @discardableResult
  func markClosed(
    id: String,
    closure: HarnessConversationClosure,
    workspaceRootPath: String? = nil,
    matchingWorkspaceId: UUID? = nil,
    onlyIfOpen: Bool = false
  ) -> Bool {
    guard isAvailable, let canonical = HarnessConversationPersistence.canonicalUUIDString(id)
    else {
      return false
    }
    let marking: ConversationChange = {
      try $0.markClosed(
        id: canonical,
        closure: closure,
        workspaceRootPath: workspaceRootPath,
        matchingWorkspaceId: matchingWorkspaceId,
        onlyIfOpen: onlyIfOpen
      )
    }
    do {
      try save([canonical], marking)
      return true
    } catch {
      NSLog("%@", "[harness] failed to mark conversation closed \(canonical): \(error)")
      return hold(canonical) { $0.closures.append(marking) }
    }
  }

  @discardableResult
  func markOpened(id: String) -> Bool {
    guard isAvailable, let canonical = HarnessConversationPersistence.canonicalUUIDString(id)
    else {
      return false
    }
    do {
      try save([canonical]) { try $0.markOpened(id: canonical) }
      return true
    } catch {
      NSLog("%@", "[harness] failed to mark conversation opened \(canonical): \(error)")
      return false
    }
  }

  func deleteConversation(id: String) throws {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(id),
      let uuid = UUID(canonical: canonical)
    else {
      throw HarnessStoreError.invalidConversationId(id)
    }
    do {
      try save([canonical]) { try $0.deleteConversation(id: canonical) }
      removePendingComposerDraft(scope: .conversation(uuid))
    } catch {
      throw mapError(error)
    }
  }

  func listConversations(
    workspaceId: UUID? = nil,
    workspaceRootPath: String? = nil,
    cwd: String? = nil,
    restorableOnly: Bool = false
  ) throws -> [HarnessConversationSummary] {
    do {
      return try read {
        try $0.listConversations(
          workspaceId: workspaceId,
          workspaceRootPath: workspaceRootPath,
          cwd: cwd,
          restorableOnly: restorableOnly
        )
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func sentMessages(in conversationId: String) throws -> SentMessages? {
    do {
      return try read(conversationId) { try $0.sentMessages(in: conversationId) }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func readOnlyCanonicalCwd(for conversationId: String) -> String? {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId) else {
      return nil
    }
    return try? read(canonical) { try $0.readOnlyCanonicalCwd(for: canonical) }
  }

  func rootKind(of id: UUID) -> HarnessAgentKind? {
    try? read(id.uuidString) { try $0.rootKind(of: id) }
  }

  func loadConversation(id: String) throws -> HarnessSavedConversation {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(id) else {
      throw HarnessStoreError.invalidConversationId(id)
    }
    do {
      guard let saved = try read(canonical, { try $0.loadConversation(id: canonical) }) else {
        throw HarnessStoreError.conversationNotFound(canonical)
      }
      return saved
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  @discardableResult
  func appendInputHistory(cwd: String, text: String, at: Date = Date()) -> Bool {
    guard let database else { return false }
    do {
      return try database.transaction {
        try database.appendInputHistory(
          cwd: cwd,
          text: text,
          createdAt: at,
          limit: retention.maxInputHistoryPerCwd
        )
      }
    } catch {
      NSLog("%@", "[harness] failed to append input history: \(error)")
      faultIfBroken(error)
      return false
    }
  }

  func loadInputHistory(cwd: String, limit: Int? = nil) throws -> [HarnessInputHistoryItem] {
    let database = try requireDatabase()
    do {
      return try database.loadInputHistory(cwd: cwd, limit: limit)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  @discardableResult
  func updateModelCache(
    kind: HarnessAgentKind,
    choice: HarnessModelChoice,
    at: Date = Date()
  ) -> Bool {
    guard !choice.configId.isEmpty else { return false }
    let storedAt = HarnessConversationPersistence.storedInstant(at)
    if let database {
      do {
        try database.transaction {
          try database.upsertModelCache(kind: kind, choice: choice, updatedAt: storedAt)
        }
      } catch {
        NSLog("%@", "[harness] failed to save model cache for \(kind.rawValue): \(error)")
        faultIfBroken(error)
        return false
      }
    }
    modelCaches[kind] = HarnessModelCacheRecord(kind: kind, choice: choice, updatedAt: storedAt)
    return true
  }

  func modelChoice(for kind: HarnessAgentKind) -> HarnessModelChoice? {
    modelCaches[kind]?.choice
  }

  func requireDatabase() throws -> HarnessConversationDatabase {
    guard let database else {
      throw HarnessStoreError.databaseUnavailable(unavailableReason ?? "unknown reason")
    }
    return database
  }

  func faultIfBroken(_ error: Error) {
    guard let sqliteError = error as? SQLiteError, sqliteError.isBroken else { return }
    guard database != nil else { return }
    let reason = "harness conversation database broke while running: \(sqliteError)"
    NSLog("%@", "[harness] \(reason)")
    disconnect(reason)
    if !didNotifyFault {
      didNotifyFault = true
      onFault?(reason)
    }
  }

  func mapError(_ error: Error) -> HarnessStoreError {
    if let storeError = error as? HarnessStoreError { return storeError }
    return .operationFailed(String(describing: error))
  }
}

extension HarnessConversationStore {
  private static func writeSyncBatch(
    _ batch: ConversationSyncBatch,
    canonicalId: String,
    into database: HarnessConversationDatabase
  ) throws {
    let orderedSessions = try validateAndSortSessions(batch.sessions)
    if !orderedSessions.contains(where: { $0.id == "s1" }),
      try !database.hasRootSession(conversationId: canonicalId)
    {
      throw HarnessStoreError.invalidSyncBatch("親セッション s1 が存在しません。")
    }
    try database.upsertConversation(
      .init(
        id: canonicalId, cwd: batch.cwd, workspaceId: batch.workspaceId,
        workspaceRootPath: batch.workspaceRootPath, title: batch.title,
        createdAt: batch.createdAt, updatedAt: batch.updatedAt,
        approvalPolicy: batch.approvalPolicy, origin: batch.origin
      ))
    if batch.clearClosure { try database.markOpened(id: canonicalId) }
    for session in orderedSessions {
      try writeSessionSyncItem(
        session, conversationId: canonicalId, updatedAt: batch.updatedAt, into: database)
    }
  }

  private static func writeSessionSyncItem(
    _ session: SessionSyncItem,
    conversationId: String,
    updatedAt: Date,
    into database: HarnessConversationDatabase
  ) throws {
    try database.upsertSession(
      .init(
        conversationId: conversationId, id: session.id, seq: session.seq, kind: session.kind,
        parentId: session.parentId, agent: session.agent, agentSource: session.agentSource,
        model: session.model, effort: session.effort, agentSessionId: session.agentSessionId,
        autoFallbackDisabled: session.autoFallbackDisabled
      ))
    if let parentId = session.parentId {
      guard
        let pSeq = try database.sessionSeq(conversationId: conversationId, sessionId: parentId),
        let cSeq = try database.sessionSeq(conversationId: conversationId, sessionId: session.id),
        pSeq < cSeq
      else {
        throw HarnessStoreError.invalidSyncBatch("子セッション \(session.id) の seq が親以下です。")
      }
    }
    let nextSeq = try database.nextEntrySeq(conversationId: conversationId, sessionId: session.id)
    guard session.startSeq == nextSeq else {
      throw HarnessStoreError.invalidSyncBatch(
        "セッション \(session.id) の startSeq(\(session.startSeq)) が期待値(\(nextSeq))と一致しません。"
      )
    }
    for (offset, entry) in session.newEntries.enumerated() {
      try database.insertEntry(
        conversationId: conversationId, sessionId: session.id,
        seq: session.startSeq + offset, entry: entry, createdAt: updatedAt
      )
    }
  }

  private static func validateAndSortSessions(
    _ sessions: [SessionSyncItem]
  ) throws -> [SessionSyncItem] {
    var seenIds = Set<String>()
    for session in sessions {
      guard !session.id.isEmpty, seenIds.insert(session.id).inserted,
        session.seq >= 1, !session.agentSessionId.isEmpty,
        (session.id == "s1") == (session.parentId == nil),
        session.parentId != session.id, session.startSeq >= 0,
        (session.agent == nil) == (session.agentSource == nil), session.agent?.isEmpty != true
      else {
        throw HarnessStoreError.invalidSyncBatch("セッション定義が不正です: \(session.id)")
      }
    }
    return sessions.sorted { $0.seq < $1.seq }
  }
}
