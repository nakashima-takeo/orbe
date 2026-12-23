import Foundation

extension HarnessConversationDatabase {
  private struct SessionKey: Hashable {
    let conversationId: String
    let sessionId: String
  }

  /// `StateDatabase.open` の `read` 内で呼ばれる読み取り専用構造検査とモデルキャッシュ読込。
  /// 構造違反は `SQLITE_CORRUPT` でフォルダ退避へ委ね、`model_caches` 不正行は該当 CLI のみ無視する。
  static func verifyAndLoadInitial(
    _ db: SQLiteDatabase
  ) throws -> [HarnessAgentKind: HarnessModelCacheRecord] {
    let database = HarnessConversationDatabase(db)
    try database.verifyForeignKeys()
    let conversationIds = try database.verifyConversations()
    let validSessions = try database.verifySessions(conversationIds: conversationIds)
    try database.verifyEntrySequences(validSessions: validSessions)
    try database.verifyStashes()
    return try database.readModelCachesLenient()
  }

  private func verifyForeignKeys() throws {
    let violations = try db.select("PRAGMA foreign_key_check", []) { $0.text(at: 0) ?? "" }
    guard violations.isEmpty else {
      let tables = Set(violations).sorted().joined(separator: ", ")
      throw Self.corrupt("foreign_key_check failed in \(tables)")
    }
  }

  private func verifyConversations() throws -> Set<String> {
    var ids = Set<String>()
    _ = try db.select(
      """
      SELECT id, cwd, workspace_id, workspace_root_path, title,
             closed_at, close_origin, closed_title, approval_policy
      FROM conversations
      """,
      []
    ) { statement in
      guard let id = statement.text(at: 0),
        HarnessConversationPersistence.isCanonicalUUID(id),
        ids.insert(id).inserted,
        statement.text(at: 1) != nil,
        HarnessConversationPersistence.decodeCanonicalUUID(statement.text(at: 2)) != nil,
        let rootPath = statement.text(at: 3), !rootPath.isEmpty,
        statement.text(at: 4) != nil,
        let rawPolicy = statement.text(at: 8),
        HarnessApprovalPolicy(rawValue: rawPolicy) != nil
      else {
        throw Self.corrupt("invalid conversation row")
      }
      _ = try Self.decodeClosure(
        closedAt: statement.optionalInt64(at: 5),
        originRaw: statement.text(at: 6),
        title: statement.text(at: 7)
      )
    }
    return ids
  }

  /// 検査する `sessions` の 1 行（DB の値そのまま）。
  struct SessionTreeRow {
    let id: String
    let seq: Int64
    let parentId: String?
    let role: String?
    let roleSourceRaw: String?
    let autoFallbackDisabled: Int64?
  }

  struct SessionTreeValidator {
    private(set) var seenIds: Set<String> = []
    private(set) var hasRoot = false
    private var lastSeq: Int64 = 0

    @discardableResult
    mutating func append(_ row: SessionTreeRow) throws -> HarnessRoleSource? {
      guard row.seq >= 1, row.seq > lastSeq else {
        throw HarnessConversationDatabase.corrupt("invalid session seq")
      }
      lastSeq = row.seq
      let roleSource: HarnessRoleSource?
      if let parentId = row.parentId {
        guard row.id != "s1", seenIds.contains(parentId),
          row.autoFallbackDisabled == 0 || row.autoFallbackDisabled == 1
        else {
          throw HarnessConversationDatabase.corrupt("invalid child session")
        }
        switch (row.role, row.roleSourceRaw) {
        case (nil, nil):
          roleSource = nil
        case (let role?, let raw?) where !role.isEmpty:
          guard let parsed = HarnessRoleSource(rawValue: raw) else {
            throw HarnessConversationDatabase.corrupt("invalid child session")
          }
          roleSource = parsed
        default:
          throw HarnessConversationDatabase.corrupt("invalid child session")
        }
      } else {
        guard row.id == "s1", seenIds.isEmpty, !hasRoot,
          row.role == nil, row.roleSourceRaw == nil, row.autoFallbackDisabled == 0
        else {
          throw HarnessConversationDatabase.corrupt("invalid root session")
        }
        hasRoot = true
        roleSource = nil
      }
      guard seenIds.insert(row.id).inserted else {
        throw HarnessConversationDatabase.corrupt("duplicate session id")
      }
      return roleSource
    }
  }

  private func verifySessions(conversationIds: Set<String>) throws -> Set<SessionKey> {
    var validators: [String: SessionTreeValidator] = [:]
    var validSessions: Set<SessionKey> = []

    _ = try db.select(
      """
      SELECT conversation_id, id, seq, kind, parent_id, role, role_source, agent_session_id,
        auto_fallback_disabled
      FROM sessions
      ORDER BY conversation_id ASC, seq ASC
      """,
      []
    ) { statement in
      guard let convId = statement.text(at: 0), conversationIds.contains(convId),
        let id = statement.text(at: 1), !id.isEmpty,
        let rawSeq = statement.optionalInt64(at: 2),
        let rawKind = statement.text(at: 3), HarnessAgentKind(rawValue: rawKind) != nil,
        let agentSessionId = statement.text(at: 7), !agentSessionId.isEmpty
      else {
        throw Self.corrupt("invalid session row")
      }
      try validators[convId, default: SessionTreeValidator()].append(
        SessionTreeRow(
          id: id,
          seq: rawSeq,
          parentId: statement.text(at: 4),
          role: statement.text(at: 5),
          roleSourceRaw: statement.text(at: 6),
          autoFallbackDisabled: statement.optionalInt64(at: 8)
        ))
      validSessions.insert(SessionKey(conversationId: convId, sessionId: id))
    }

    guard conversationIds.allSatisfy({ validators[$0]?.hasRoot == true }) else {
      throw Self.corrupt("conversation missing root session s1")
    }
    return validSessions
  }

  private func verifyEntrySequences(validSessions: Set<SessionKey>) throws {
    let hasEmptyType =
      try db.select("SELECT EXISTS(SELECT 1 FROM entries WHERE length(entry_type) = 0)", []) {
        $0.int64(at: 0) != 0
      }.first ?? false
    if hasEmptyType {
      throw Self.corrupt("empty entry_type in entries")
    }

    _ = try db.select(
      """
      SELECT conversation_id, session_id, COUNT(*), MIN(seq), MAX(seq)
      FROM entries
      GROUP BY conversation_id, session_id
      """,
      []
    ) { statement in
      guard let convId = statement.text(at: 0),
        let sessionId = statement.text(at: 1),
        validSessions.contains(SessionKey(conversationId: convId, sessionId: sessionId))
      else {
        throw Self.corrupt("orphan entries group")
      }
      let count = statement.int64(at: 2)
      let minSeq = statement.int64(at: 3)
      let maxSeq = statement.int64(at: 4)
      guard count > 0, minSeq == 0, maxSeq == count - 1 else {
        throw Self.corrupt("non-contiguous entry seq")
      }
    }
  }

  private func verifyStashes() throws {
    let hasInvalidRow =
      try db.select(
        "SELECT EXISTS(SELECT 1 FROM stashes WHERE seq < 1 OR length(text) = 0)", []
      ) { $0.int64(at: 0) != 0 }.first ?? false
    if hasInvalidRow { throw Self.corrupt("invalid stash row") }
  }

  private func readModelCachesLenient() throws -> [HarnessAgentKind: HarnessModelCacheRecord] {
    var caches: [HarnessAgentKind: HarnessModelCacheRecord] = [:]
    _ = try db.select(
      "SELECT kind, config_id, current_value, options_json, updated_at FROM model_caches",
      []
    ) { statement in
      guard let rawKind = statement.text(at: 0),
        let kind = HarnessAgentKind(rawValue: rawKind),
        let configId = statement.text(at: 1), !configId.isEmpty,
        let currentValue = statement.text(at: 2),
        let optionsJSON = statement.text(at: 3),
        let options = try? decoder.decode(
          [HarnessACPSelectOption].self,
          from: Data(optionsJSON.utf8)
        )
      else {
        NSLog("[harness] ignoring corrupt model_caches row")
        return
      }
      caches[kind] = HarnessModelCacheRecord(
        kind: kind,
        choice: HarnessModelChoice(
          configId: configId,
          currentValue: currentValue,
          options: options
        ),
        updatedAt: HarnessConversationPersistence.date(statement.int64(at: 4))
      )
    }
    return caches
  }
}
