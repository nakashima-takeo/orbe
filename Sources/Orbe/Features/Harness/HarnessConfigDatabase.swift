import Foundation
import SQLite3

/// ハーネス設定 DB の同期 CRUD と起動時全列検査。更新はすべて `ON CONFLICT ... DO UPDATE` を用いる。
final class HarnessConfigDatabase {
  struct LoadedState {
    let trustRecords: [HarnessTrustKey: HarnessTrustRecord]
    let globalRoleAssignments: [String: HarnessRoleAssignment]
    let workspaceRoleAssignments: [UUID: [String: HarnessRoleAssignment]]
    let instructions: HarnessConfigInstructionState
  }

  struct Opened {
    let database: HarnessConfigDatabase
    let initialState: LoadedState
  }

  let db: SQLiteDatabase

  init(_ db: SQLiteDatabase) {
    self.db = db
  }

  func transaction<T>(_ body: () throws -> T) throws -> T {
    try db.transaction(body)
  }

  /// `StateDatabase.open` の `read` 内で呼ばれるファイルシステム非依存の全行・全列検証。
  /// 違反時は `SQLITE_CORRUPT` を投げ、`StateDatabase` の `config-broken-<日時>` 退避へ委ねる。
  static func verifyAndLoadInitial(_ db: SQLiteDatabase) throws -> LoadedState {
    let database = HarnessConfigDatabase(db)
    let trust = try database.loadAndVerifyTrustRecords()
    let global = try database.loadAndVerifyGlobalAssignments()
    let workspace = try database.loadAndVerifyWorkspaceAssignments()
    let instructions = try database.loadAndVerifyInstructions()
    return LoadedState(
      trustRecords: trust,
      globalRoleAssignments: global,
      workspaceRoleAssignments: workspace,
      instructions: instructions
    )
  }

  func upsertTrust(_ record: HarnessTrustRecord) throws {
    try db.run(
      """
      INSERT INTO repository_trust (
        repo_scope_kind, repo_scope_path, target_kind, target_name, digest_sha256, trusted_at
      )
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(repo_scope_kind, repo_scope_path, target_kind, target_name) DO UPDATE SET
        digest_sha256 = excluded.digest_sha256,
        trusted_at = excluded.trusted_at
      """,
      [
        .text(record.scope.kind.rawValue),
        .text(record.scope.path),
        .text(record.kind.rawValue),
        .text(record.name),
        .text(record.digestSHA256),
        .integer(HarnessConfigPersistence.millis(record.trustedAt)),
      ]
    )
  }

  func deleteTrust(
    scope: HarnessRepositoryScope, kind: HarnessTrustTargetKind, name: String
  ) throws -> Bool {
    try db.run(
      """
      DELETE FROM repository_trust
      WHERE repo_scope_kind = ? AND repo_scope_path = ? AND target_kind = ? AND target_name = ?
      """,
      [
        .text(scope.kind.rawValue),
        .text(scope.path),
        .text(kind.rawValue),
        .text(name),
      ]
    )
    return try changesCount() > 0
  }

  func upsertGlobalRoleAssignment(
    roleName: String, assignment: HarnessRoleAssignment, updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO global_role_assignments (role_name, agent, model, updated_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(role_name) DO UPDATE SET
        agent = excluded.agent,
        model = excluded.model,
        updated_at = excluded.updated_at
      """,
      [
        .text(roleName),
        .text(assignment.kind.rawValue),
        assignment.model.map(SQLiteValue.text) ?? .null,
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteGlobalRoleAssignment(roleName: String) throws -> Bool {
    try db.run("DELETE FROM global_role_assignments WHERE role_name = ?", [.text(roleName)])
    return try changesCount() > 0
  }

  func upsertWorkspaceRoleAssignment(
    workspaceId: UUID, roleName: String, assignment: HarnessRoleAssignment, updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO workspace_role_assignments (workspace_id, role_name, agent, model, updated_at)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(workspace_id, role_name) DO UPDATE SET
        agent = excluded.agent,
        model = excluded.model,
        updated_at = excluded.updated_at
      """,
      [
        .text(workspaceId.uuidString),
        .text(roleName),
        .text(assignment.kind.rawValue),
        assignment.model.map(SQLiteValue.text) ?? .null,
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteWorkspaceRoleAssignment(workspaceId: UUID, roleName: String) throws -> Bool {
    try db.run(
      "DELETE FROM workspace_role_assignments WHERE workspace_id = ? AND role_name = ?",
      [.text(workspaceId.uuidString), .text(roleName)]
    )
    return try changesCount() > 0
  }

  func deleteWorkspaceData(workspaceId: UUID) throws -> Int {
    let idText = SQLiteValue.text(workspaceId.uuidString)
    try db.run("DELETE FROM workspace_role_assignments WHERE workspace_id = ?", [idText])
    let assignmentCount = try changesCount()
    try db.run("DELETE FROM workspace_instructions WHERE workspace_id = ?", [idText])
    let instructionCount = try changesCount()
    return assignmentCount + instructionCount
  }

  private func loadAndVerifyTrustRecords() throws -> [HarnessTrustKey: HarnessTrustRecord] {
    var records: [HarnessTrustKey: HarnessTrustRecord] = [:]
    _ = try db.select(
      """
      SELECT repo_scope_kind, repo_scope_path, target_kind, target_name, digest_sha256, trusted_at
      FROM repository_trust
      """,
      []
    ) { statement in
      guard let kindRaw = statement.text(at: 0),
        let scopeKind = HarnessRepositoryScopeKind(rawValue: kindRaw),
        let scopePath = statement.text(at: 1),
        let scope = HarnessRepositoryScope(kind: scopeKind, path: scopePath),
        let targetKindRaw = statement.text(at: 2),
        let targetKind = HarnessTrustTargetKind(rawValue: targetKindRaw),
        let targetName = statement.text(at: 3),
        HarnessConfigPersistence.isValidTargetName(targetName, kind: targetKind),
        let digest = statement.text(at: 4),
        HarnessConfigPersistence.isValidDigestSHA256(digest),
        let trustedAtMillis = statement.optionalInt64(at: 5)
      else {
        throw Self.corrupt("invalid repository_trust row")
      }
      let record = HarnessTrustRecord(
        scope: scope,
        kind: targetKind,
        name: targetName,
        digestSHA256: digest,
        trustedAt: HarnessConfigPersistence.date(trustedAtMillis)
      )
      guard records[record.key] == nil else {
        throw Self.corrupt("duplicate repository_trust key")
      }
      records[record.key] = record
    }
    return records
  }

  private func loadAndVerifyGlobalAssignments() throws -> [String: HarnessRoleAssignment] {
    var assignments: [String: HarnessRoleAssignment] = [:]
    _ = try db.select(
      "SELECT role_name, agent, model, updated_at FROM global_role_assignments",
      []
    ) { statement in
      guard let roleName = statement.text(at: 0),
        HarnessConfigPersistence.isValidRoleName(roleName),
        let agentRaw = statement.text(at: 1),
        let agent = HarnessAgentKind(rawValue: agentRaw),
        statement.optionalInt64(at: 3) != nil
      else {
        throw Self.corrupt("invalid global_role_assignments row")
      }
      let model = try Self.decodeOptionalModel(statement, at: 2)
      guard assignments[roleName] == nil else {
        throw Self.corrupt("duplicate global_role_assignments role_name")
      }
      assignments[roleName] = HarnessRoleAssignment(kind: agent, model: model)
    }
    return assignments
  }

  private func loadAndVerifyWorkspaceAssignments() throws
    -> [UUID: [String: HarnessRoleAssignment]]
  {
    var assignments: [UUID: [String: HarnessRoleAssignment]] = [:]
    _ = try db.select(
      "SELECT workspace_id, role_name, agent, model, updated_at FROM workspace_role_assignments",
      []
    ) { statement in
      guard let workspaceId = HarnessConfigPersistence.decodeCanonicalUUID(statement.text(at: 0)),
        let roleName = statement.text(at: 1),
        HarnessConfigPersistence.isValidRoleName(roleName),
        let agentRaw = statement.text(at: 2),
        let agent = HarnessAgentKind(rawValue: agentRaw),
        statement.optionalInt64(at: 4) != nil
      else {
        throw Self.corrupt("invalid workspace_role_assignments row")
      }
      let model = try Self.decodeOptionalModel(statement, at: 3)
      guard assignments[workspaceId]?[roleName] == nil else {
        throw Self.corrupt("duplicate workspace_role_assignments key")
      }
      assignments[workspaceId, default: [:]][roleName] = HarnessRoleAssignment(
        kind: agent, model: model)
    }
    return assignments
  }

  private static func decodeOptionalModel(_ statement: SQLiteStatement, at column: Int) throws
    -> String?
  {
    if statement.isNull(at: column) { return nil }
    guard let model = statement.text(at: column),
      HarnessConfigPersistence.isValidModel(model)
    else {
      throw corrupt("invalid model column")
    }
    return model
  }

  func changesCount() throws -> Int {
    try db.select("SELECT changes()", []) { $0.int(at: 0) }.first ?? 0
  }

  static func corrupt(_ message: String) -> SQLiteError {
    SQLiteError(code: SQLITE_CORRUPT, message: message)
  }
}
