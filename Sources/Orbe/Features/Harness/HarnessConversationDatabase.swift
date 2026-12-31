import Foundation
import OrbeSessionLog
import SQLite3

final class HarnessConversationDatabase {
  struct Opened {
    let database: HarnessConversationDatabase
    let modelCaches: [HarnessAgentKind: HarnessModelCacheRecord]
  }

  struct ConversationRowInput {
    let id: String
    let cwd: String
    let workspaceId: UUID
    let workspaceRootPath: String
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let approvalPolicy: HarnessApprovalPolicy
    let origin: HarnessConversationOrigin
  }

  struct SessionRowInput {
    let conversationId: String
    let id: String
    let seq: Int
    let kind: HarnessAgentKind
    let parentId: String?
    let agent: String?
    let agentSource: HarnessExtensionSource?
    let model: String?
    let effort: String?
    let agentSessionId: String
    let autoFallbackDisabled: Bool
  }

  let db: SQLiteDatabase
  let encoder: JSONEncoder
  let decoder: JSONDecoder

  init(_ db: SQLiteDatabase) {
    self.db = db
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    self.encoder = encoder
    self.decoder = JSONDecoder()
  }

  func transaction<T>(_ body: () throws -> T) throws -> T {
    try db.transaction(body)
  }

  func withoutSaving<T>(_ body: () throws -> T) throws -> T {
    try db.withoutSaving(body)
  }

  func upsertConversation(_ input: ConversationRowInput) throws {
    let sanitizedTitle = HarnessTextSanitizer.sanitizeTitle(input.title)
    try db.run(
      """
      INSERT INTO conversations (
        id, cwd, workspace_id, workspace_root_path, title, created_at, updated_at,
        closed_at, close_origin, closed_title, approval_policy, origin
      )
      VALUES (?, ?, ?, ?, ?, ?, ?, NULL, NULL, NULL, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        title = excluded.title,
        updated_at = excluded.updated_at,
        approval_policy = excluded.approval_policy
      """,
      [
        .text(input.id),
        .text(input.cwd),
        .text(input.workspaceId.uuidString),
        .text(input.workspaceRootPath),
        .text(sanitizedTitle),
        .date(input.createdAt),
        .date(input.updatedAt),
        .text(input.approvalPolicy.rawValue),
        .text(input.origin.rawValue),
      ]
    )
  }

  func upsertSession(_ input: SessionRowInput) throws {
    try db.run(
      """
      INSERT INTO sessions (
        conversation_id, id, seq, kind, parent_id, agent, agent_source, model, agent_session_id,
        auto_fallback_disabled, effort
      )
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(conversation_id, id) DO UPDATE SET
        kind = excluded.kind,
        model = excluded.model,
        agent_session_id = excluded.agent_session_id,
        effort = excluded.effort
      """,
      [
        .text(input.conversationId),
        .text(input.id),
        .integer(Int64(input.seq)),
        .text(input.kind.rawValue),
        .optional(input.parentId),
        .optional(input.agent),
        .optional(input.agentSource?.rawValue),
        .optional(input.model),
        .text(input.agentSessionId),
        .integer(input.autoFallbackDisabled ? 1 : 0),
        .optional(input.effort),
      ]
    )
  }

  func hasRootSession(conversationId: String) throws -> Bool {
    try db.select(
      "SELECT 1 FROM sessions WHERE conversation_id = ? AND id = 's1' LIMIT 1",
      [.text(conversationId)]
    ) { _ in true }.first ?? false
  }

  func sessionSeq(conversationId: String, sessionId: String) throws -> Int? {
    try db.select(
      "SELECT seq FROM sessions WHERE conversation_id = ? AND id = ?",
      [.text(conversationId), .text(sessionId)]
    ) { $0.int(at: 0) }.first
  }

  func nextEntrySeq(conversationId: String, sessionId: String) throws -> Int {
    try db.select(
      """
      SELECT COALESCE(MAX(seq) + 1, 0) FROM entries
      WHERE conversation_id = ? AND session_id = ?
      """,
      [.text(conversationId), .text(sessionId)]
    ) { $0.int(at: 0) }.first ?? 0
  }

  func deleteEntries(conversationId: String, sessionId: String, from seq: Int) throws {
    try db.run(
      "DELETE FROM entries WHERE conversation_id = ? AND session_id = ? AND seq >= ?",
      [.text(conversationId), .text(sessionId), .integer(Int64(seq))]
    )
  }

  func deleteSession(conversationId: String, sessionId: String) throws {
    try db.run(
      "DELETE FROM sessions WHERE conversation_id = ? AND id = ?",
      [.text(conversationId), .text(sessionId)]
    )
  }

  func insertEntry(
    conversationId: String,
    sessionId: String,
    seq: Int,
    entry: HarnessEntry,
    createdAt: Date
  ) throws {
    let json = try encodeJSON(entry)
    try db.run(
      """
      INSERT INTO entries (conversation_id, session_id, seq, entry_type, payload_json, created_at)
      VALUES (?, ?, ?, ?, ?, ?)
      """,
      [
        .text(conversationId),
        .text(sessionId),
        .integer(Int64(seq)),
        .text(entry.entryType),
        .text(json),
        .date(createdAt),
      ]
    )
  }

  func markClosed(
    id: String,
    closure: HarnessConversationClosure,
    workspaceRootPath: String?,
    matchingWorkspaceId: UUID? = nil,
    onlyIfOpen: Bool = false
  ) throws {
    let whereClause = onlyIfOpen ? "WHERE id = ? AND closed_at IS NULL" : "WHERE id = ?"
    let rootClause: String
    var values: [SQLiteValue] = []
    if let rootPath = workspaceRootPath {
      guard !rootPath.isEmpty else { throw HarnessStoreError.invalidWorkspaceRootPath }
      if let matchingWorkspaceId {
        rootClause =
          "workspace_root_path = CASE WHEN workspace_id = ? THEN ? ELSE workspace_root_path END, "
        values.append(.text(matchingWorkspaceId.uuidString))
        values.append(.text(rootPath))
      } else {
        rootClause = "workspace_root_path = ?, "
        values.append(.text(rootPath))
      }
    } else {
      rootClause = ""
    }
    values.append(contentsOf: [
      .date(closure.closedAt),
      .text(closure.origin.rawValue),
      .optional(closure.title),
      .text(id),
    ])
    try db.run(
      """
      UPDATE conversations
      SET \(rootClause)closed_at = ?, close_origin = ?, closed_title = ?
      \(whereClause)
      """,
      values
    )
  }

  func markOpened(id: String) throws {
    try db.run(
      """
      UPDATE conversations
      SET closed_at = NULL, close_origin = NULL, closed_title = NULL
      WHERE id = ?
      """,
      [.text(id)]
    )
  }

  func deleteConversation(id: String) throws {
    try db.run("DELETE FROM conversations WHERE id = ?", [.text(id)])
    try deleteConversationDraftData(conversationId: id)
  }

  func pruneClosedConversations(holding: Set<String>, limit: Int) throws -> [UUID] {
    let cap = max(0, limit)
    let closedIds = try db.select(
      """
      SELECT id FROM conversations
      WHERE closed_at IS NOT NULL AND origin = ?
      ORDER BY closed_at DESC, updated_at DESC, id DESC
      """,
      [.text(HarnessConversationOrigin.manual.rawValue)]
    ) { row in
      guard let id = row.uuid(at: 0) else { throw Self.corrupt("invalid conversation id") }
      return id
    }

    var kept = 0
    var toDelete: [UUID] = []
    for id in closedIds where !holding.contains(id.uuidString) {
      if kept < cap {
        kept += 1
      } else {
        toDelete.append(id)
      }
    }
    for id in toDelete {
      try deleteConversation(id: id.uuidString)
    }
    return toDelete
  }

  func appendInputHistory(cwd: String, text: String, createdAt: Date, limit: Int) throws -> Bool {
    let cap = max(0, limit)
    if cap == 0 {
      try db.run("DELETE FROM input_history WHERE cwd = ?", [.text(cwd)])
      return false
    }
    let latest = try db.select(
      "SELECT text FROM input_history WHERE cwd = ? ORDER BY id DESC LIMIT 1",
      [.text(cwd)]
    ) { $0.text(at: 0) }.first.flatMap { $0 }
    if latest == text { return false }

    try db.run(
      "INSERT INTO input_history (cwd, text, created_at) VALUES (?, ?, ?)",
      [.text(cwd), .text(text), .date(createdAt)]
    )
    try db.run(
      """
      DELETE FROM input_history
      WHERE cwd = ? AND id NOT IN (
        SELECT id FROM input_history WHERE cwd = ? ORDER BY id DESC LIMIT ?
      )
      """,
      [.text(cwd), .text(cwd), .integer(Int64(cap))]
    )
    return true
  }

  func upsertModelCache(
    kind: HarnessAgentKind,
    choice: HarnessModelChoice,
    updatedAt: Date
  ) throws {
    let optionsJSON = try encodeJSON(choice.options)
    try db.run(
      """
      INSERT INTO model_caches (kind, config_id, current_value, options_json, updated_at)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(kind) DO UPDATE SET
        config_id = excluded.config_id,
        current_value = excluded.current_value,
        options_json = excluded.options_json,
        updated_at = excluded.updated_at
      """,
      [
        .text(kind.rawValue),
        .text(choice.configId),
        .text(choice.currentValue),
        .text(optionsJSON),
        .date(updatedAt),
      ]
    )
  }

  func encodeJSON<T: Encodable>(_ value: T) throws -> String {
    let data = try encoder.encode(value)
    guard let json = String(bytes: data, encoding: .utf8) else {
      throw HarnessStoreError.operationFailed("JSON の UTF-8 変換に失敗しました。")
    }
    return json
  }

  static func corrupt(_ message: String) -> SQLiteError {
    SQLiteError(code: SQLITE_CORRUPT, message: message)
  }
}
