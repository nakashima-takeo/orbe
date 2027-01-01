import Foundation
import OrbeSessionLog

extension HarnessConversationDatabase {
  private struct ConversationHeader {
    let id: String
    let cwd: String
    let workspaceId: UUID
    let workspaceRootPath: String
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let closure: HarnessConversationClosure?
    let approvalPolicy: HarnessApprovalPolicy
    let origin: HarnessConversationOrigin
    let nextTurnModel: HarnessNextTurnModel?
  }

  private struct SessionMetadata {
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

  func listConversations(
    workspaceId: UUID? = nil,
    workspaceRootPath: String? = nil,
    cwd: String? = nil,
    restorableOnly: Bool = false
  ) throws -> [HarnessConversationSummary] {
    var clauses: [String] = []
    var values: [SQLiteValue] = []
    if let workspaceId {
      clauses.append("c.workspace_id = ?")
      values.append(.text(workspaceId.uuidString))
    }
    if let workspaceRootPath {
      clauses.append("c.workspace_root_path = ?")
      values.append(.text(workspaceRootPath))
    }
    if let cwd {
      clauses.append("c.cwd = ?")
      values.append(.text(cwd))
    }
    if restorableOnly {
      clauses.append("c.closed_at IS NOT NULL AND c.origin = ?")
      values.append(.text(HarnessConversationOrigin.manual.rawValue))
    }
    let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
    let orderSQL =
      restorableOnly
      ? "ORDER BY c.closed_at DESC, c.updated_at DESC, c.id DESC"
      : "ORDER BY c.updated_at DESC, c.id DESC"

    return try db.select(
      """
      SELECT c.id, c.cwd, c.workspace_id, c.workspace_root_path, c.title,
             c.created_at, c.updated_at, c.closed_at, c.close_origin, c.closed_title,
             c.approval_policy, c.origin, s.kind, s.model
      FROM conversations c
      LEFT JOIN sessions s ON s.conversation_id = c.id AND s.id = 's1'
      \(whereSQL)
      \(orderSQL)
      """,
      values,
      Self.decodeSummaryRow
    )
  }

  private static func decodeSummaryRow(
    _ statement: SQLiteStatement
  ) throws -> HarnessConversationSummary {
    guard let id = statement.text(at: 0),
      HarnessConversationPersistence.isCanonicalUUID(id),
      let rowCwd = statement.text(at: 1),
      let rowWorkspaceId = statement.uuid(at: 2),
      let rootPath = statement.text(at: 3), !rootPath.isEmpty,
      let title = statement.text(at: 4),
      let createdAt = statement.optionalInt64(at: 5),
      let updatedAt = statement.optionalInt64(at: 6),
      let rawPolicy = statement.text(at: 10),
      HarnessApprovalPolicy(rawValue: rawPolicy) != nil,
      let rawOrigin = statement.text(at: 11),
      HarnessConversationOrigin(rawValue: rawOrigin) != nil,
      let rawKind = statement.text(at: 12),
      let rootKind = HarnessAgentKind(rawValue: rawKind)
    else {
      throw Self.corrupt("invalid conversation summary row")
    }
    let closure = try decodeClosure(
      closedAt: statement.optionalInt64(at: 7),
      originRaw: statement.text(at: 8),
      title: statement.text(at: 9)
    )
    return HarnessConversationSummary(
      id: id,
      cwd: rowCwd,
      workspaceId: rowWorkspaceId,
      workspaceRootPath: rootPath,
      title: title,
      rootKind: rootKind,
      rootModel: statement.text(at: 13),
      createdAt: Date(millisSince1970: createdAt),
      updatedAt: Date(millisSince1970: updatedAt),
      closure: closure
    )
  }

  func readOnlyCanonicalCwd(for conversationId: String) throws -> String? {
    let rows = try db.select(
      "SELECT cwd FROM conversations WHERE id = ? LIMIT 1",
      [.text(conversationId)]
    ) { statement in
      statement.text(at: 0)
    }
    guard let cwd = rows.first ?? nil, !cwd.isEmpty else { return nil }
    return cwd
  }

  func rootKind(of id: UUID) throws -> HarnessAgentKind? {
    try db.select(
      "SELECT kind FROM sessions WHERE conversation_id = ? AND id = 's1'", [.uuid(id)]
    ) { $0.text(at: 0).flatMap(HarnessAgentKind.init) }.first ?? nil
  }

  func loadConversation(id: String) throws -> HarnessSavedConversation? {
    guard let header = try readConversationHeader(id: id) else { return nil }
    let sessionMetas = try readSessionMetadata(conversationId: id)
    let validSessionIds = Set(sessionMetas.map(\.id))
    let entriesBySession = try readAndValidateEntries(
      conversationId: id,
      validSessionIds: validSessionIds
    )
    let savedSessions = sessionMetas.map { meta in
      HarnessSavedSession(
        id: meta.id,
        seq: meta.seq,
        kind: meta.kind,
        parentId: meta.parentId,
        agent: meta.agent,
        agentSource: meta.agentSource,
        model: meta.model,
        effort: meta.effort,
        agentSessionId: meta.agentSessionId,
        autoFallbackDisabled: meta.autoFallbackDisabled,
        entries: entriesBySession[meta.id] ?? []
      )
    }
    return HarnessSavedConversation(
      id: header.id,
      cwd: header.cwd,
      workspaceId: header.workspaceId,
      workspaceRootPath: header.workspaceRootPath,
      title: header.title,
      createdAt: header.createdAt,
      updatedAt: header.updatedAt,
      closure: header.closure,
      approvalPolicy: header.approvalPolicy,
      origin: header.origin,
      nextTurnModel: header.nextTurnModel,
      sessions: savedSessions
    )
  }

  private func readConversationHeader(id: String) throws -> ConversationHeader? {
    let rows = try db.select(
      """
      SELECT id, cwd, workspace_id, workspace_root_path, title, created_at, updated_at,
             closed_at, close_origin, closed_title, approval_policy, origin,
             next_turn_kind, next_turn_model, next_turn_effort
      FROM conversations WHERE id = ?
      """,
      [.text(id)]
    ) { statement -> ConversationHeader in
      guard let rowId = statement.text(at: 0),
        HarnessConversationPersistence.isCanonicalUUID(rowId),
        let cwd = statement.text(at: 1),
        let workspaceId = statement.uuid(at: 2),
        let rootPath = statement.text(at: 3), !rootPath.isEmpty,
        let title = statement.text(at: 4),
        let createdAt = statement.optionalInt64(at: 5),
        let updatedAt = statement.optionalInt64(at: 6),
        let rawPolicy = statement.text(at: 10),
        let approvalPolicy = HarnessApprovalPolicy(rawValue: rawPolicy),
        let rawOrigin = statement.text(at: 11),
        let origin = HarnessConversationOrigin(rawValue: rawOrigin)
      else {
        throw Self.corrupt("invalid conversation header row")
      }
      let closure = try Self.decodeClosure(
        closedAt: statement.optionalInt64(at: 7),
        originRaw: statement.text(at: 8),
        title: statement.text(at: 9)
      )
      return ConversationHeader(
        id: rowId,
        cwd: cwd,
        workspaceId: workspaceId,
        workspaceRootPath: rootPath,
        title: title,
        createdAt: Date(millisSince1970: createdAt),
        updatedAt: Date(millisSince1970: updatedAt),
        closure: closure,
        approvalPolicy: approvalPolicy,
        origin: origin,
        nextTurnModel: try Self.decodeNextTurnModel(
          kindRaw: statement.text(at: 12), model: statement.text(at: 13),
          effort: statement.text(at: 14))
      )
    }
    return rows.first
  }

  private func readSessionMetadata(conversationId: String) throws -> [SessionMetadata] {
    var validator = SessionTreeValidator()
    let rows = try db.select(
      """
      SELECT id, seq, kind, parent_id, agent, agent_source, model, agent_session_id,
        auto_fallback_disabled, effort
      FROM sessions WHERE conversation_id = ? ORDER BY seq ASC
      """,
      [.text(conversationId)]
    ) { statement in
      guard let id = statement.text(at: 0), !id.isEmpty,
        let rawSeq = statement.optionalInt64(at: 1),
        let rawKind = statement.text(at: 2),
        let kind = HarnessAgentKind(rawValue: rawKind),
        let agentSessionId = statement.text(at: 7), !agentSessionId.isEmpty
      else {
        throw Self.corrupt("invalid session metadata row")
      }
      let parentId = statement.text(at: 3)
      let agent = statement.text(at: 4)
      let rawAutoFallbackDisabled = statement.optionalInt64(at: 8)
      let agentSource = try validator.append(
        SessionTreeRow(
          id: id,
          seq: rawSeq,
          parentId: parentId,
          agent: agent,
          agentSourceRaw: statement.text(at: 5),
          autoFallbackDisabled: rawAutoFallbackDisabled
        ))
      return SessionMetadata(
        id: id,
        seq: Int(rawSeq),
        kind: kind,
        parentId: parentId,
        agent: agent,
        agentSource: agentSource,
        model: statement.text(at: 6),
        effort: statement.text(at: 9),
        agentSessionId: agentSessionId,
        autoFallbackDisabled: rawAutoFallbackDisabled == 1
      )
    }
    guard validator.hasRoot else { throw Self.corrupt("conversation missing root session s1") }
    return rows
  }

  private func readAndValidateEntries(
    conversationId: String,
    validSessionIds: Set<String>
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
      guard let sessionId = statement.text(at: 0), !sessionId.isEmpty,
        let rawSeq = statement.optionalInt64(at: 1),
        let entryType = statement.text(at: 2), !entryType.isEmpty,
        !statement.isNull(at: 3)
      else {
        throw Self.corrupt("invalid entry row")
      }
      guard validSessionIds.contains(sessionId) else {
        throw Self.corrupt("orphan entry session_id")
      }
      let seq = Int(rawSeq)
      guard seq == (result[sessionId]?.count ?? 0) else {
        throw Self.corrupt("non-contiguous entry seq")
      }
      guard let payloadJSON = statement.text(at: 3),
        let entry = try? decoder.decode(HarnessEntry.self, from: Data(payloadJSON.utf8)),
        entry.entryType == entryType
      else {
        throw HarnessStoreError.corruptConversation(conversationId)
      }
      result[sessionId, default: []].append(entry)
    }
    return result
  }

  static func decodeNextTurnModel(
    kindRaw: String?, model: String?, effort: String?
  ) throws -> HarnessNextTurnModel? {
    guard let kindRaw else {
      guard model == nil, effort == nil else {
        throw Self.corrupt("conversation has next_turn_model or next_turn_effort without a kind")
      }
      return nil
    }
    guard let kind = HarnessAgentKind(rawValue: kindRaw) else {
      throw Self.corrupt("conversation has invalid next_turn_kind")
    }
    return HarnessNextTurnModel(
      selection: .init(
        kind: kind, model: model.map(HarnessHandoffModelSelection.explicit) ?? .cliDefault),
      effort: effort)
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
      closedAt: Date(millisSince1970: closedAt),
      origin: origin,
      title: title
    )
  }
}
