import Foundation
import SQLite3

/// ハーネス設定 DB の同期 CRUD と起動時全列検査。更新はすべて `ON CONFLICT ... DO UPDATE` を用いる。
final class HarnessConfigDatabase {
  struct LoadedState {
    let trustRecords: [HarnessTrustKey: HarnessTrustRecord]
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
    let trust = try database.loadAndVerifyTrustRecords()
    let fallback = try database.loadAndVerifyFallbackState()
    let instructions = try database.loadAndVerifyInstructions()
    return LoadedState(trustRecords: trust, fallback: fallback, instructions: instructions)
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

  func deleteWorkspaceData(workspaceId: UUID) throws -> Int {
    let idText = SQLiteValue.text(workspaceId.uuidString)
    var deleted = 0
    for table in [
      "workspace_instructions", "workspace_fallback_priorities",
      "workspace_role_fallback_priorities",
    ] {
      try db.run("DELETE FROM \(table) WHERE workspace_id = ?", [idText])
      deleted += try changesCount()
    }
    return deleted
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

  func changesCount() throws -> Int {
    try db.select("SELECT changes()", []) { $0.int(at: 0) }.first ?? 0
  }

  static func corrupt(_ message: String) -> SQLiteError {
    SQLiteError(code: SQLITE_CORRUPT, message: message)
  }
}
