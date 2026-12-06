import Foundation
import OrbeSessionLog

extension HarnessConversationDatabase {
  private struct ConversationHeader {
    let id: String
    let cwd: String
    let workspaceRootPath: String
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let closure: HarnessConversationClosure?
  }

  private struct SessionMetadata {
    let id: String
    let seq: Int
    let kind: HarnessAgentKind
    let parentId: String?
    let role: String?
    let roleSource: HarnessRoleSource?
    let model: String?
    let agentSessionId: String
  }

  func listConversations(
    workspaceRootPath: String? = nil,
    cwd: String? = nil,
    closedOnly: Bool = false
  ) throws -> [HarnessConversationSummary] {
    var clauses: [String] = []
    var values: [SQLiteValue] = []
    if let workspaceRootPath {
      clauses.append("c.workspace_root_path = ?")
      values.append(.text(workspaceRootPath))
    }
    if let cwd {
      clauses.append("c.cwd = ?")
      values.append(.text(cwd))
    }
    if closedOnly { clauses.append("c.closed_at IS NOT NULL") }
    let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
    let orderSQL =
      closedOnly
      ? "ORDER BY c.closed_at DESC, c.updated_at DESC, c.id DESC"
      : "ORDER BY c.updated_at DESC, c.id DESC"

    return try db.select(
      """
      SELECT c.id, c.cwd, c.workspace_root_path, c.title, c.created_at, c.updated_at,
             c.closed_at, c.close_origin, c.closed_title, s.kind, s.model
      FROM conversations c
      JOIN sessions s ON s.conversation_id = c.id AND s.id = 's1'
      \(whereSQL)
      \(orderSQL)
      """,
      values
    ) { statement in
      guard let id = statement.text(at: 0),
        let rowCwd = statement.text(at: 1),
        let rootPath = statement.text(at: 2), !rootPath.isEmpty,
        let title = statement.text(at: 3),
        let rawKind = statement.text(at: 9),
        let rootKind = HarnessAgentKind(rawValue: rawKind)
      else {
        throw Self.corrupt("invalid conversation summary row")
      }
      let closure = try Self.decodeClosure(
        closedAt: statement.optionalInt64(at: 6),
        originRaw: statement.text(at: 7),
        title: statement.text(at: 8)
      )
      return HarnessConversationSummary(
        id: id,
        cwd: rowCwd,
        workspaceRootPath: rootPath,
        title: title,
        rootKind: rootKind,
        rootModel: statement.text(at: 10),
        createdAt: HarnessConversationPersistence.date(statement.int64(at: 4)),
        updatedAt: HarnessConversationPersistence.date(statement.int64(at: 5)),
        closure: closure
      )
    }
  }

  /// 対象会話のみ `entries.payload_json` を復号する。個別破損は `corruptConversation` として閉じ込める。
  func loadConversation(id: String) throws -> HarnessSavedConversation? {
    guard let header = try readConversationHeader(id: id) else { return nil }
    let sessionMetas = try readSessionMetadata(conversationId: id)
    let entriesBySession = try readAndValidateEntries(conversationId: id)
    let savedSessions = sessionMetas.map { meta in
      HarnessSavedSession(
        id: meta.id,
        seq: meta.seq,
        kind: meta.kind,
        parentId: meta.parentId,
        role: meta.role,
        roleSource: meta.roleSource,
        model: meta.model,
        agentSessionId: meta.agentSessionId,
        entries: entriesBySession[meta.id] ?? []
      )
    }
    return HarnessSavedConversation(
      id: header.id,
      cwd: header.cwd,
      workspaceRootPath: header.workspaceRootPath,
      title: header.title,
      createdAt: header.createdAt,
      updatedAt: header.updatedAt,
      closure: header.closure,
      sessions: savedSessions
    )
  }

  func loadInputHistory(cwd: String, limit: Int? = nil) throws -> [HarnessInputHistoryItem] {
    let sql: String
    var values: [SQLiteValue] = [.text(cwd)]
    if let limit {
      sql =
        "SELECT id, cwd, text, created_at FROM input_history "
        + "WHERE cwd = ? ORDER BY id DESC LIMIT ?"
      values.append(.integer(Int64(max(0, limit))))
    } else {
      sql = "SELECT id, cwd, text, created_at FROM input_history WHERE cwd = ? ORDER BY id DESC"
    }
    return try db.select(sql, values) { statement in
      HarnessInputHistoryItem(
        id: statement.int64(at: 0),
        cwd: statement.text(at: 1) ?? cwd,
        text: statement.text(at: 2) ?? "",
        createdAt: HarnessConversationPersistence.date(statement.int64(at: 3))
      )
    }
  }

  private func readConversationHeader(id: String) throws -> ConversationHeader? {
    let rows = try db.select(
      """
      SELECT id, cwd, workspace_root_path, title, created_at, updated_at,
             closed_at, close_origin, closed_title
      FROM conversations WHERE id = ?
      """,
      [.text(id)]
    ) { statement -> ConversationHeader in
      guard let rowId = statement.text(at: 0),
        let cwd = statement.text(at: 1),
        let rootPath = statement.text(at: 2), !rootPath.isEmpty,
        let title = statement.text(at: 3)
      else {
        throw HarnessStoreError.corruptConversation(id)
      }
      let closure: HarnessConversationClosure?
      do {
        closure = try Self.decodeClosure(
          closedAt: statement.optionalInt64(at: 6),
          originRaw: statement.text(at: 7),
          title: statement.text(at: 8)
        )
      } catch {
        throw HarnessStoreError.corruptConversation(id)
      }
      return ConversationHeader(
        id: rowId,
        cwd: cwd,
        workspaceRootPath: rootPath,
        title: title,
        createdAt: HarnessConversationPersistence.date(statement.int64(at: 4)),
        updatedAt: HarnessConversationPersistence.date(statement.int64(at: 5)),
        closure: closure
      )
    }
    return rows.first
  }

  private func readSessionMetadata(conversationId: String) throws -> [SessionMetadata] {
    let rows = try db.select(
      """
      SELECT id, seq, kind, parent_id, role, role_source, model, agent_session_id
      FROM sessions WHERE conversation_id = ? ORDER BY seq ASC
      """,
      [.text(conversationId)]
    ) { statement in
      guard let id = statement.text(at: 0),
        let rawKind = statement.text(at: 2),
        let kind = HarnessAgentKind(rawValue: rawKind),
        let agentSessionId = statement.text(at: 7), !agentSessionId.isEmpty
      else {
        throw HarnessStoreError.corruptConversation(conversationId)
      }
      let roleSource: HarnessRoleSource?
      if let rawSource = statement.text(at: 5) {
        guard let parsed = HarnessRoleSource(rawValue: rawSource) else {
          throw HarnessStoreError.corruptConversation(conversationId)
        }
        roleSource = parsed
      } else {
        roleSource = nil
      }
      return SessionMetadata(
        id: id,
        seq: statement.int(at: 1),
        kind: kind,
        parentId: statement.text(at: 3),
        role: statement.text(at: 4),
        roleSource: roleSource,
        model: statement.text(at: 6),
        agentSessionId: agentSessionId
      )
    }
    guard !rows.isEmpty else { throw HarnessStoreError.corruptConversation(conversationId) }
    return rows
  }

  private func readAndValidateEntries(
    conversationId: String
  ) throws -> [String: [HarnessEntry]] {
    var result: [String: [HarnessEntry]] = [:]
    _ = try db.select(
      """
      SELECT session_id, seq, entry_type, payload_json
      FROM entries WHERE conversation_id = ?
      ORDER BY session_id ASC, seq ASC
      """,
      [.text(conversationId)]
    ) { statement in
      guard let sessionId = statement.text(at: 0),
        let entryType = statement.text(at: 2), !entryType.isEmpty,
        let payloadJSON = statement.text(at: 3)
      else {
        throw HarnessStoreError.corruptConversation(conversationId)
      }
      let seq = statement.int(at: 1)
      var list = result[sessionId] ?? []
      guard seq == list.count else {
        throw HarnessStoreError.corruptConversation(conversationId)
      }
      guard let entry = try? decoder.decode(HarnessEntry.self, from: Data(payloadJSON.utf8)),
        entry.entryType == entryType
      else {
        throw HarnessStoreError.corruptConversation(conversationId)
      }
      list.append(entry)
      result[sessionId] = list
    }
    return result
  }

  static func decodeClosure(
    closedAt: Int64?,
    originRaw: String?,
    title: String?
  ) throws -> HarnessConversationClosure? {
    guard let closedAt else {
      guard originRaw == nil, title == nil else {
        throw Self.corrupt("open conversation has close_origin or closed_title")
      }
      return nil
    }
    guard let originRaw, let origin = SessionEvent.CloseOrigin(rawValue: originRaw) else {
      throw Self.corrupt("closed conversation missing valid close_origin")
    }
    if let title, title.isEmpty {
      throw Self.corrupt("closed conversation has empty closed_title")
    }
    return HarnessConversationClosure(
      closedAt: HarnessConversationPersistence.date(closedAt),
      origin: origin,
      title: title
    )
  }
}
