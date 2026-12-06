import Foundation

/// ハーネス会話 DB の `@MainActor` 窓口。運転中破損時は接続を手放して `onFault` を 1 回だけ通知し、
/// 退避を次回起動の構造検査へ委ねる。
@MainActor
final class HarnessConversationStore {
  struct SessionSyncItem {
    let id: String
    let seq: Int
    let kind: HarnessAgentKind
    let parentId: String?
    let role: String?
    let roleSource: HarnessRoleSource?
    let model: String?
    let agentSessionId: String
    let startSeq: Int
    let newEntries: [HarnessEntry]
  }

  struct ConversationSyncBatch {
    let conversationId: String
    let cwd: String
    let workspaceRootPath: String
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let clearClosure: Bool
    let sessions: [SessionSyncItem]
  }

  private var database: HarnessConversationDatabase?
  private(set) var unavailableReason: String?
  let retention: HarnessConversationPersistence.Retention
  private(set) var modelCaches: [HarnessAgentKind: HarnessModelCacheRecord]
  var onFault: ((String) -> Void)?
  private var didNotifyFault = false

  var isAvailable: Bool { database != nil }

  init(
    opening: HarnessConversationPersistence.Opening,
    retention: HarnessConversationPersistence.Retention = .default,
    onFault: ((String) -> Void)? = nil
  ) {
    self.retention = retention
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
    }
    return store
  }

  static func inMemory(
    retention: HarnessConversationPersistence.Retention = .default
  ) -> HarnessConversationStore {
    HarnessConversationStore(opening: .refused("in-memory session"), retention: retention)
  }

  /// 接続を解放して排他ロック解除と WAL 書き戻しを明示実行する。
  func close() {
    guard database != nil else { return }
    database = nil
    unavailableReason = "database closed"
  }

  @discardableResult
  func pruneClosedConversations(holding: Set<String> = [], limit: Int? = nil) -> Int {
    guard let database else { return 0 }
    let normalized = Set(holding.compactMap(HarnessConversationPersistence.canonicalUUIDString))
    let targetLimit = limit ?? retention.maxClosedConversations
    do {
      return try database.transaction {
        try database.pruneClosedConversations(holding: normalized, limit: targetLimit)
      }
    } catch {
      NSLog("[harness] failed to prune closed conversations: \(error)")
      faultIfBroken(error)
      return 0
    }
  }

  @discardableResult
  func syncConversation(_ batch: ConversationSyncBatch) -> Bool {
    guard let database else { return false }
    guard HarnessConversationPersistence.isCanonicalUUID(batch.conversationId),
      !batch.workspaceRootPath.isEmpty
    else {
      return false
    }
    do {
      try database.transaction {
        try database.upsertConversation(
          .init(
            id: batch.conversationId,
            cwd: batch.cwd,
            workspaceRootPath: batch.workspaceRootPath,
            title: batch.title,
            createdAt: batch.createdAt,
            updatedAt: batch.updatedAt
          )
        )
        if batch.clearClosure {
          try database.markOpened(id: batch.conversationId)
        }
        for session in batch.sessions {
          try database.upsertSession(
            .init(
              conversationId: batch.conversationId,
              id: session.id,
              seq: session.seq,
              kind: session.kind,
              parentId: session.parentId,
              role: session.role,
              roleSource: session.roleSource,
              model: session.model,
              agentSessionId: session.agentSessionId
            )
          )
          for (offset, entry) in session.newEntries.enumerated() {
            try database.insertEntry(
              conversationId: batch.conversationId,
              sessionId: session.id,
              seq: session.startSeq + offset,
              entry: entry,
              createdAt: batch.updatedAt
            )
          }
        }
      }
      return true
    } catch {
      NSLog("[harness] failed to sync conversation \(batch.conversationId): \(error)")
      faultIfBroken(error)
      return false
    }
  }

  @discardableResult
  func markClosed(
    id: String,
    closure: HarnessConversationClosure,
    workspaceRootPath: String? = nil
  ) -> Bool {
    guard let database, let canonical = HarnessConversationPersistence.canonicalUUIDString(id)
    else {
      return false
    }
    do {
      try database.transaction {
        try database.markClosed(
          id: canonical,
          closure: closure,
          workspaceRootPath: workspaceRootPath
        )
      }
      return true
    } catch {
      NSLog("[harness] failed to mark conversation closed \(canonical): \(error)")
      faultIfBroken(error)
      return false
    }
  }

  @discardableResult
  func markOpened(id: String) -> Bool {
    guard let database, let canonical = HarnessConversationPersistence.canonicalUUIDString(id)
    else {
      return false
    }
    do {
      try database.transaction {
        try database.markOpened(id: canonical)
      }
      return true
    } catch {
      NSLog("[harness] failed to mark conversation opened \(canonical): \(error)")
      faultIfBroken(error)
      return false
    }
  }

  func deleteConversation(id: String) throws {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(id) else {
      throw HarnessStoreError.invalidConversationId(id)
    }
    let database = try requireDatabase()
    do {
      try database.transaction {
        try database.deleteConversation(id: canonical)
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func listConversations(
    workspaceRootPath: String? = nil,
    cwd: String? = nil,
    closedOnly: Bool = false
  ) throws -> [HarnessConversationSummary] {
    let database = try requireDatabase()
    do {
      return try database.listConversations(
        workspaceRootPath: workspaceRootPath,
        cwd: cwd,
        closedOnly: closedOnly
      )
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func loadConversation(id: String) throws -> HarnessSavedConversation {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(id) else {
      throw HarnessStoreError.invalidConversationId(id)
    }
    let database = try requireDatabase()
    do {
      guard let saved = try database.loadConversation(id: canonical) else {
        throw HarnessStoreError.conversationNotFound(canonical)
      }
      return saved
    } catch let error as HarnessStoreError {
      throw error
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
      NSLog("[harness] failed to append input history: \(error)")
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

  func updateModelCache(
    kind: HarnessAgentKind,
    choice: HarnessModelChoice,
    at: Date = Date()
  ) {
    let storedAt = HarnessConversationPersistence.storedInstant(at)
    modelCaches[kind] = HarnessModelCacheRecord(kind: kind, choice: choice, updatedAt: storedAt)
    guard let database else { return }
    do {
      try database.transaction {
        try database.upsertModelCache(kind: kind, choice: choice, updatedAt: storedAt)
      }
    } catch {
      NSLog("[harness] failed to save model cache for \(kind.rawValue): \(error)")
      faultIfBroken(error)
    }
  }

  func modelChoice(for kind: HarnessAgentKind) -> HarnessModelChoice? {
    modelCaches[kind]?.choice
  }

  private func requireDatabase() throws -> HarnessConversationDatabase {
    guard let database else {
      throw HarnessStoreError.databaseUnavailable(unavailableReason ?? "unknown reason")
    }
    return database
  }

  private func faultIfBroken(_ error: Error) {
    guard let sqliteError = error as? SQLiteError, sqliteError.isBroken else { return }
    guard database != nil else { return }
    let reason = "harness conversation database broke while running: \(sqliteError)"
    NSLog("[harness] \(reason)")
    database = nil
    unavailableReason = reason
    if !didNotifyFault {
      didNotifyFault = true
      onFault?(reason)
    }
  }

  private func mapError(_ error: Error) -> HarnessStoreError {
    if let storeError = error as? HarnessStoreError { return storeError }
    return .operationFailed(String(describing: error))
  }
}
