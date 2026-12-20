import Foundation
import SQLite3

/// ハーネス設定 DB の同期 CRUD と起動時全列検査。更新はすべて `ON CONFLICT ... DO UPDATE` を用いる。
final class HarnessConfigDatabase {
  struct LoadedState {
    let sharedInstructionTrust:
      [HarnessSharedInstructionTrustKey: HarnessSharedInstructionTrustRecord]
    let extensions: HarnessExtensionConfigState
    let fallback: HarnessFallbackConfigState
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
    return LoadedState(
      sharedInstructionTrust: try database.loadAndVerifySharedInstructionTrust(),
      extensions: try database.loadAndVerifyExtensionState(),
      fallback: try database.loadAndVerifyFallbackState(),
      instructions: try database.loadAndVerifyInstructions())
  }

  func upsertSharedInstructionTrust(_ record: HarnessSharedInstructionTrustRecord) throws {
    try db.run(
      """
      INSERT INTO shared_instruction_trust (
        repo_scope_kind, repo_scope_path, file_name, digest_sha256, trusted_at
      )
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(repo_scope_kind, repo_scope_path, file_name) DO UPDATE SET
        digest_sha256 = excluded.digest_sha256,
        trusted_at = excluded.trusted_at
      """,
      [
        .text(record.scope.kind.rawValue),
        .text(record.scope.path),
        .text(record.file.rawValue),
        .text(record.digestSHA256),
        .integer(HarnessConfigPersistence.millis(record.trustedAt)),
      ]
    )
  }

  func deleteSharedInstructionTrust(
    scope: HarnessRepositoryScope, file: HarnessSharedInstructionFile
  ) throws -> Bool {
    try db.run(
      """
      DELETE FROM shared_instruction_trust
      WHERE repo_scope_kind = ? AND repo_scope_path = ? AND file_name = ?
      """,
      [.text(scope.kind.rawValue), .text(scope.path), .text(file.rawValue)]
    )
    return try changesCount() > 0
  }

  func deleteWorkspaceData(workspaceId: UUID) throws -> Int {
    let idText = SQLiteValue.text(workspaceId.uuidString)
    var deleted = 0
    for table in [
      "workspace_instructions", "workspace_fallback_priorities",
      "workspace_role_fallback_priorities", "workspace_plugin_states",
    ] {
      try db.run("DELETE FROM \(table) WHERE workspace_id = ?", [idText])
      deleted += try changesCount()
    }
    return deleted
  }

  private func loadAndVerifySharedInstructionTrust() throws
    -> [HarnessSharedInstructionTrustKey: HarnessSharedInstructionTrustRecord]
  {
    var records: [HarnessSharedInstructionTrustKey: HarnessSharedInstructionTrustRecord] = [:]
    _ = try db.select(
      """
      SELECT repo_scope_kind, repo_scope_path, file_name, digest_sha256, trusted_at
      FROM shared_instruction_trust
      """,
      []
    ) { statement in
      guard let scope = Self.decodeScope(statement, kindAt: 0, pathAt: 1),
        let file = statement.text(at: 2).flatMap(HarnessSharedInstructionFile.init(rawValue:)),
        let digest = statement.text(at: 3),
        HarnessConfigPersistence.isValidDigestSHA256(digest),
        let trustedAtMillis = statement.optionalInt64(at: 4)
      else {
        throw Self.corrupt("invalid shared_instruction_trust row")
      }
      let record = HarnessSharedInstructionTrustRecord(
        scope: scope, file: file, digestSHA256: digest,
        trustedAt: HarnessConfigPersistence.date(trustedAtMillis))
      guard records[record.key] == nil else {
        throw Self.corrupt("duplicate shared_instruction_trust key")
      }
      records[record.key] = record
    }
    return records
  }

  static func decodeScope(
    _ statement: SQLiteStatement, kindAt kindIndex: Int, pathAt pathIndex: Int
  ) -> HarnessRepositoryScope? {
    guard
      let kind = statement.text(at: kindIndex).flatMap(HarnessRepositoryScopeKind.init(rawValue:)),
      let path = statement.text(at: pathIndex)
    else { return nil }
    return HarnessRepositoryScope(kind: kind, path: path)
  }

  func changesCount() throws -> Int {
    try db.select("SELECT changes()", []) { $0.int(at: 0) }.first ?? 0
  }

  static func corrupt(_ message: String) -> SQLiteError {
    SQLiteError(code: SQLITE_CORRUPT, message: message)
  }
}
