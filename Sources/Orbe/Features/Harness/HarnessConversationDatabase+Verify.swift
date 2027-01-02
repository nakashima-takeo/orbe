import Foundation
import os

extension HarnessConversationDatabase {
  private struct SessionKey: Hashable {
    let conversationId: String
    let sessionId: String
  }

  static func verifyAndLoadInitial(
    _ db: SQLiteDatabase
  ) throws -> [HarnessAgentKind: HarnessModelCacheRecord] {
    let database = HarnessConversationDatabase(db)
    try database.verifyForeignKeys()
    let conversationIds = try database.verifyConversations()
    let validSessions = try database.verifySessions(conversationIds: conversationIds)
    try database.verifyEntrySequences(validSessions: validSessions)
    try database.verifyStashes()
    try database.verifyComposerDrafts()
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
             closed_at, close_origin, closed_title, approval_policy, origin,
             next_turn_kind, next_turn_model, next_turn_effort
      FROM conversations
      """,
      []
    ) { statement in
      guard let id = statement.text(at: 0),
        HarnessConversationPersistence.isCanonicalUUID(id),
        ids.insert(id).inserted,
        statement.text(at: 1) != nil,
        statement.uuid(at: 2) != nil,
        let rootPath = statement.text(at: 3), !rootPath.isEmpty,
        statement.text(at: 4) != nil,
        let rawPolicy = statement.text(at: 8),
        HarnessApprovalPolicy(rawValue: rawPolicy) != nil,
        let rawOrigin = statement.text(at: 9),
        HarnessConversationOrigin(rawValue: rawOrigin) != nil
      else {
        throw Self.corrupt("invalid conversation row")
      }
      _ = try Self.decodeClosure(
        closedAt: statement.optionalInt64(at: 5),
        originRaw: statement.text(at: 6),
        title: statement.text(at: 7)
      )
      _ = try Self.decodeNextTurnModel(
        kindRaw: statement.text(at: 10), model: statement.text(at: 11),
        effort: statement.text(at: 12))
    }
    return ids
  }

  struct SessionTreeRow {
    let id: String
    let seq: Int64
    let parentId: String?
    let agent: String?
    let agentSourceRaw: String?
    let autoFallbackDisabled: Int64?
  }

  struct SessionTreeValidator {
    private(set) var seenIds: Set<String> = []
    private(set) var hasRoot = false
    private var lastSeq: Int64 = 0

    @discardableResult
    mutating func append(_ row: SessionTreeRow) throws -> HarnessExtensionSource? {
      guard row.seq >= 1, row.seq > lastSeq else {
        throw HarnessConversationDatabase.corrupt("invalid session seq")
      }
      lastSeq = row.seq
      if let parentId = row.parentId {
        guard row.id != "s1", seenIds.contains(parentId) else {
          throw HarnessConversationDatabase.corrupt("invalid child session")
        }
      } else {
        guard row.id == "s1", seenIds.isEmpty, !hasRoot else {
          throw HarnessConversationDatabase.corrupt("invalid root session")
        }
        hasRoot = true
      }
      guard seenIds.insert(row.id).inserted else {
        throw HarnessConversationDatabase.corrupt("duplicate session id")
      }
      guard row.autoFallbackDisabled == 0 || row.autoFallbackDisabled == 1 else {
        throw HarnessConversationDatabase.corrupt("invalid session auto_fallback_disabled")
      }
      return try Self.agentSource(agent: row.agent, raw: row.agentSourceRaw)
    }

    private static func agentSource(agent: String?, raw: String?) throws -> HarnessExtensionSource?
    {
      if agent == nil, raw == nil { return nil }
      guard let agent, !agent.isEmpty, let raw, let source = HarnessExtensionSource(rawValue: raw)
      else {
        throw HarnessConversationDatabase.corrupt("invalid session agent")
      }
      return source
    }
  }

  private func verifySessions(conversationIds: Set<String>) throws -> Set<SessionKey> {
    var validators: [String: SessionTreeValidator] = [:]
    var validSessions: Set<SessionKey> = []

    _ = try db.select(
      """
      SELECT conversation_id, id, seq, kind, parent_id, agent, agent_source, agent_session_id,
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
          agent: statement.text(at: 5),
          agentSourceRaw: statement.text(at: 6),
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

  static let validDraftText = "typeof(text) = 'text' AND length(text) > 0"
  static let validStashItem = "typeof(seq) = 'integer' AND seq >= 1 AND \(validDraftText)"

  private func verifyStashes() throws {
    try verifyConversationDraftRows(in: "stashes", condition: Self.validStashItem)
    try verifyHomeDraftRows(in: "home_stashes", condition: Self.validStashItem)
  }

  private func verifyComposerDrafts() throws {
    try verifyConversationDraftRows(in: "composer_drafts", condition: Self.validDraftText)
    try verifyHomeDraftRows(
      in: "home_composer_draft",
      condition: "typeof(singleton) = 'integer' AND singleton = 1 AND \(Self.validDraftText)")
  }

  private func verifyConversationDraftRows(in table: String, condition: String) throws {
    _ = try db.select(
      """
      SELECT conversation_id, typeof(conversation_id) = 'text' AND \(condition), text
      FROM \(table)
      """, []
    ) { row in
      guard row.int(at: 1) == 1, row.uuid(at: 0) != nil, let text = row.text(at: 2), !text.isEmpty
      else {
        throw Self.corrupt("invalid \(table) row")
      }
    }
  }

  private func verifyHomeDraftRows(in table: String, condition: String) throws {
    _ = try db.select("SELECT \(condition), text FROM \(table)", []) { row in
      guard row.int(at: 0) == 1, let text = row.text(at: 1), !text.isEmpty else {
        throw Self.corrupt("invalid \(table) row")
      }
    }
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
        Log.harness.warning("ignoring corrupt model_caches row")
        return
      }
      caches[kind] = HarnessModelCacheRecord(
        kind: kind,
        choice: HarnessModelChoice(
          configId: configId,
          currentValue: currentValue,
          options: options
        ),
        updatedAt: statement.date(at: 4)
      )
    }
    return caches
  }
}
