import Foundation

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
      [.text(Self.encodeChain(chain)), .date(updatedAt)]
    )
  }

  func deleteGlobalFallbackPriority() throws {
    try db.run("DELETE FROM global_fallback_priority", [])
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
      [.text(kind.rawValue), .date(updatedAt)]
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
      [.text(kind.rawValue), .text(model), .date(updatedAt)]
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
        .date(updatedAt),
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
        let model = statement.text(at: 1), HarnessIdentifier.isValidModelName(model),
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

  static func encodeChain(_ chain: [HarnessFallbackCandidate]) -> String {
    let array = chain.map { candidate in
      var object = ["agent": candidate.kind.rawValue, "model": candidate.model]
      object["note"] = candidate.note
      return object
    }
    guard
      let data = try? JSONSerialization.data(withJSONObject: array, options: [.sortedKeys])
    else { return "[]" }
    // swiftlint:disable:next optional_data_string_conversion
    return String(decoding: data, as: UTF8.self)
  }

  static func decodeChain(_ raw: String?) -> [HarnessFallbackCandidate]? {
    guard let raw, let data = raw.data(using: .utf8),
      let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
      array.count <= HarnessFallbackCandidate.maxChainCount
    else { return nil }
    var seen: Set<HarnessFallbackCandidateKey> = []
    var chain: [HarnessFallbackCandidate] = []
    for element in array {
      guard let object = element as? [String: Any],
        Set(object.keys).subtracting(["note"]) == ["agent", "model"],
        let agent = (object["agent"] as? String).flatMap(HarnessAgentKind.init(rawValue:)),
        let model = object["model"] as? String, HarnessIdentifier.isValidModelName(model)
      else { return nil }
      var note: String?
      if let rawNote = object["note"] {
        guard let stored = rawNote as? String, HarnessFallbackCandidate.isValidStoredNote(stored)
        else { return nil }
        note = stored
      }
      let candidate = HarnessFallbackCandidate(kind: agent, model: model, note: note)
      guard seen.insert(candidate.key).inserted else { return nil }
      chain.append(candidate)
    }
    return chain
  }
}
