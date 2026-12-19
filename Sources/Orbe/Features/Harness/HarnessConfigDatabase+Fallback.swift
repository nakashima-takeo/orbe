import Foundation

/// フォールバック優先順（全体・役割 × グローバル・WS）・直近手動選択・プール温存の SQL と起動時全行検証。
extension HarnessConfigDatabase {
  func upsertGlobalFallbackPriority(_ chain: [HarnessFallbackCandidate], updatedAt: Date) throws {
    try db.run(
      """
      INSERT INTO global_fallback_priority (singleton, entries_json, updated_at)
      VALUES (1, ?, ?)
      ON CONFLICT(singleton) DO UPDATE SET
        entries_json = excluded.entries_json,
        updated_at = excluded.updated_at
      """,
      [.text(Self.encodeChain(chain)), .integer(HarnessConfigPersistence.millis(updatedAt))]
    )
  }

  func deleteGlobalFallbackPriority() throws -> Bool {
    try db.run("DELETE FROM global_fallback_priority", [])
    return try changesCount() > 0
  }

  func upsertWorkspaceFallbackPriority(
    workspaceId: UUID, chain: [HarnessFallbackCandidate], updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO workspace_fallback_priorities (workspace_id, entries_json, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(workspace_id) DO UPDATE SET
        entries_json = excluded.entries_json,
        updated_at = excluded.updated_at
      """,
      [
        .text(workspaceId.uuidString), .text(Self.encodeChain(chain)),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteWorkspaceFallbackPriority(workspaceId: UUID) throws -> Bool {
    try db.run(
      "DELETE FROM workspace_fallback_priorities WHERE workspace_id = ?",
      [.text(workspaceId.uuidString)])
    return try changesCount() > 0
  }

  func upsertGlobalRoleFallbackPriority(
    roleName: String, chain: [HarnessFallbackCandidate], updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO global_role_fallback_priorities (role_name, entries_json, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(role_name) DO UPDATE SET
        entries_json = excluded.entries_json,
        updated_at = excluded.updated_at
      """,
      [
        .text(roleName), .text(Self.encodeChain(chain)),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteGlobalRoleFallbackPriority(roleName: String) throws -> Bool {
    try db.run(
      "DELETE FROM global_role_fallback_priorities WHERE role_name = ?", [.text(roleName)])
    return try changesCount() > 0
  }

  func upsertWorkspaceRoleFallbackPriority(
    workspaceId: UUID, roleName: String, chain: [HarnessFallbackCandidate], updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO workspace_role_fallback_priorities (
        workspace_id, role_name, entries_json, updated_at
      )
      VALUES (?, ?, ?, ?)
      ON CONFLICT(workspace_id, role_name) DO UPDATE SET
        entries_json = excluded.entries_json,
        updated_at = excluded.updated_at
      """,
      [
        .text(workspaceId.uuidString), .text(roleName), .text(Self.encodeChain(chain)),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteWorkspaceRoleFallbackPriority(workspaceId: UUID, roleName: String) throws -> Bool {
    try db.run(
      "DELETE FROM workspace_role_fallback_priorities WHERE workspace_id = ? AND role_name = ?",
      [.text(workspaceId.uuidString), .text(roleName)])
    return try changesCount() > 0
  }

  func upsertLastManualAgent(_ kind: HarnessAgentKind, updatedAt: Date) throws {
    try db.run(
      """
      INSERT INTO last_manual_selection (singleton, agent, updated_at)
      VALUES (1, ?, ?)
      ON CONFLICT(singleton) DO UPDATE SET
        agent = excluded.agent,
        updated_at = excluded.updated_at
      """,
      [.text(kind.rawValue), .integer(HarnessConfigPersistence.millis(updatedAt))]
    )
  }

  func upsertLastManualCLIModel(kind: HarnessAgentKind, model: String, updatedAt: Date) throws {
    try db.run(
      """
      INSERT INTO last_manual_cli_models (agent, model, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(agent) DO UPDATE SET
        model = excluded.model,
        updated_at = excluded.updated_at
      """,
      [.text(kind.rawValue), .text(model), .integer(HarnessConfigPersistence.millis(updatedAt))]
    )
  }

  func deleteLastManualCLIModel(kind: HarnessAgentKind) throws {
    try db.run("DELETE FROM last_manual_cli_models WHERE agent = ?", [.text(kind.rawValue)])
  }

  func insertReservedPool(_ key: HarnessQuotaPoolKey, updatedAt: Date) throws {
    try db.run(
      """
      INSERT INTO reserved_quota_pools (agent, pool_id, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(agent, pool_id) DO UPDATE SET updated_at = excluded.updated_at
      """,
      [
        .text(key.kind.rawValue), .text(key.poolId),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteReservedPool(_ key: HarnessQuotaPoolKey) throws {
    try db.run(
      "DELETE FROM reserved_quota_pools WHERE agent = ? AND pool_id = ?",
      [.text(key.kind.rawValue), .text(key.poolId)])
  }

  func loadAndVerifyFallbackState() throws -> HarnessFallbackConfigState {
    var state = HarnessFallbackConfigState()
    var globalRows = 0
    _ = try db.select(
      "SELECT singleton, entries_json, updated_at FROM global_fallback_priority", []
    ) { statement in
      guard statement.optionalInt64(at: 0) == 1, statement.optionalInt64(at: 2) != nil,
        let chain = Self.decodeChain(statement.text(at: 1)), !chain.isEmpty
      else { throw Self.corrupt("invalid global_fallback_priority row") }
      globalRows += 1
      guard globalRows == 1 else { throw Self.corrupt("duplicate global_fallback_priority row") }
      state.globalChain = chain
    }
    _ = try db.select(
      "SELECT workspace_id, entries_json, updated_at FROM workspace_fallback_priorities", []
    ) { statement in
      guard let workspaceId = HarnessConfigPersistence.decodeCanonicalUUID(statement.text(at: 0)),
        statement.optionalInt64(at: 2) != nil,
        let chain = Self.decodeChain(statement.text(at: 1))
      else { throw Self.corrupt("invalid workspace_fallback_priorities row") }
      guard state.workspaceChains[workspaceId] == nil else {
        throw Self.corrupt("duplicate workspace_fallback_priorities key")
      }
      state.workspaceChains[workspaceId] = chain
    }
    _ = try db.select(
      "SELECT role_name, entries_json, updated_at FROM global_role_fallback_priorities", []
    ) { statement in
      guard let roleName = statement.text(at: 0),
        HarnessConfigPersistence.isValidRoleName(roleName),
        statement.optionalInt64(at: 2) != nil,
        let chain = Self.decodeChain(statement.text(at: 1)), !chain.isEmpty
      else { throw Self.corrupt("invalid global_role_fallback_priorities row") }
      guard state.globalRoleChains[roleName] == nil else {
        throw Self.corrupt("duplicate global_role_fallback_priorities key")
      }
      state.globalRoleChains[roleName] = chain
    }
    _ = try db.select(
      """
      SELECT workspace_id, role_name, entries_json, updated_at
      FROM workspace_role_fallback_priorities
      """, []
    ) { statement in
      guard let workspaceId = HarnessConfigPersistence.decodeCanonicalUUID(statement.text(at: 0)),
        let roleName = statement.text(at: 1),
        HarnessConfigPersistence.isValidRoleName(roleName),
        statement.optionalInt64(at: 3) != nil,
        let chain = Self.decodeChain(statement.text(at: 2))
      else { throw Self.corrupt("invalid workspace_role_fallback_priorities row") }
      guard state.workspaceRoleChains[workspaceId]?[roleName] == nil else {
        throw Self.corrupt("duplicate workspace_role_fallback_priorities key")
      }
      state.workspaceRoleChains[workspaceId, default: [:]][roleName] = chain
    }
    try loadAndVerifyManualSelection(into: &state)
    try loadAndVerifyReservedPools(into: &state)
    return state
  }

  private func loadAndVerifyManualSelection(into state: inout HarnessFallbackConfigState) throws {
    var selectionRows = 0
    let selectionSQL = "SELECT singleton, agent, updated_at FROM last_manual_selection"
    _ = try db.select(selectionSQL, []) { statement in
      guard statement.optionalInt64(at: 0) == 1, statement.optionalInt64(at: 2) != nil,
        let agent = statement.text(at: 1).flatMap(HarnessAgentKind.init(rawValue:))
      else { throw Self.corrupt("invalid last_manual_selection row") }
      selectionRows += 1
      guard selectionRows == 1 else { throw Self.corrupt("duplicate last_manual_selection row") }
      state.lastManualAgent = agent
    }
    let modelsSQL = "SELECT agent, model, updated_at FROM last_manual_cli_models"
    _ = try db.select(modelsSQL, []) { statement in
      guard let agent = statement.text(at: 0).flatMap(HarnessAgentKind.init(rawValue:)),
        let model = statement.text(at: 1), HarnessConfigPersistence.isValidModel(model),
        statement.optionalInt64(at: 2) != nil
      else { throw Self.corrupt("invalid last_manual_cli_models row") }
      guard state.lastManualCLIModels[agent] == nil else {
        throw Self.corrupt("duplicate last_manual_cli_models key")
      }
      state.lastManualCLIModels[agent] = model
    }
  }

  private func loadAndVerifyReservedPools(into state: inout HarnessFallbackConfigState) throws {
    let poolsSQL = "SELECT agent, pool_id, updated_at FROM reserved_quota_pools"
    _ = try db.select(poolsSQL, []) { statement in
      guard let agent = statement.text(at: 0).flatMap(HarnessAgentKind.init(rawValue:)),
        let poolId = statement.text(at: 1), HarnessQuotaPoolKey.isValidPoolId(poolId),
        statement.optionalInt64(at: 2) != nil
      else { throw Self.corrupt("invalid reserved_quota_pools row") }
      let key = HarnessQuotaPoolKey(kind: agent, poolId: poolId)
      guard state.reservedPools.insert(key).inserted else {
        throw Self.corrupt("duplicate reserved_quota_pools key")
      }
    }
  }

  /// `[{"agent": "...", "model": "..."}]` の正準 JSON。
  static func encodeChain(_ chain: [HarnessFallbackCandidate]) -> String {
    let array = chain.map { ["agent": $0.kind.rawValue, "model": $0.model] }
    guard
      let data = try? JSONSerialization.data(withJSONObject: array, options: [.sortedKeys])
    else { return "[]" }
    // swiftlint:disable:next optional_data_string_conversion
    return String(decoding: data, as: UTF8.self)
  }

  /// 各要素が `agent`・`model` の 2 キーだけを持ち、上限件数以内・重複なし・字句が正しいときだけ復号する。
  static func decodeChain(_ raw: String?) -> [HarnessFallbackCandidate]? {
    guard let raw, let data = raw.data(using: .utf8),
      let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
      array.count <= HarnessFallbackCandidate.maxChainCount
    else { return nil }
    var seen: Set<HarnessFallbackCandidate> = []
    var chain: [HarnessFallbackCandidate] = []
    for element in array {
      guard let object = element as? [String: Any], Set(object.keys) == ["agent", "model"],
        let agent = (object["agent"] as? String).flatMap(HarnessAgentKind.init(rawValue:)),
        let model = object["model"] as? String, HarnessConfigPersistence.isValidModel(model)
      else { return nil }
      let candidate = HarnessFallbackCandidate(kind: agent, model: model)
      guard seen.insert(candidate).inserted else { return nil }
      chain.append(candidate)
    }
    return chain
  }
}
