import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス設定 DB の v1 → v3・v2 → v3 移行——既存の表を無損失で保ち、旧信頼記録のうちチーム共有ファイルの
/// 行だけを新しい表へ移し、リポジトリ信頼とプラグイン有効／無効の 3 表を空で作る——を守る。
///
/// 壊れると何が起きるか。更新後の初回起動でチーム共有ファイルの信頼・ローカル指示・フォールバック優先順が消える、
/// 旧スキル・役割の信頼記録が新しい信頼として誤って引き継がれる、または移行後の DB が退避される。
extension HarnessConfigStoreTests {
  private static let legacyTrustSchema = """
    CREATE TABLE repository_trust (
      repo_scope_kind TEXT NOT NULL CHECK (repo_scope_kind IN ('git', 'directory')),
      repo_scope_path TEXT NOT NULL CHECK (length(repo_scope_path) > 0),
      target_kind TEXT NOT NULL CHECK (target_kind IN ('skill', 'role', 'instruction_file')),
      target_name TEXT NOT NULL CHECK (length(target_name) > 0),
      digest_sha256 TEXT NOT NULL CHECK (length(digest_sha256) = 64),
      trusted_at INTEGER NOT NULL,
      PRIMARY KEY (repo_scope_kind, repo_scope_path, target_kind, target_name)
    ) STRICT;
    """

  /// v2 の DB は既存の表を保ったまま v3 へ移り、チーム共有ファイルの信頼記録だけを引き継ぐ。
  func testV2DatabaseMigratesToV3CarryingOnlySharedInstructionTrust() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("migrate-v2/config", isDirectory: true)
    let scope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/migrate/.git"))

    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setInstruction("global-note", scope: .global, at: Self.baseTime)
    try seed.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .global, at: Self.baseTime)
    try seed.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")], scope: .global)
    try seed.setPoolReserved(true, kind: .claude, poolId: "plan")
    let before = seed.snapshot()
    seed.close()

    try downgradeToV2(folder: folder, scope: scope)

    let migrated = HarnessConfigStore.open(folder: folder)
    XCTAssertTrue(migrated.isAvailable)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "v2 は退避せず移行する")
    let after = migrated.snapshot()
    XCTAssertEqual(after.instructions, before.instructions, "ローカル指示とチーム共有方針を保つ")
    XCTAssertEqual(after.fallback, before.fallback, "フォールバック関連の表を保つ")
    XCTAssertEqual(after.extensions, .empty, "リポジトリ信頼とプラグイン有効／無効は空で始まる")
    XCTAssertEqual(
      migrated.sharedInstructionTrustRecords(),
      [
        HarnessSharedInstructionTrustRecord(
          scope: scope, file: .agentsMd, digestSHA256: Self.digest2,
          trustedAt: HarnessConfigPersistence.date(2)),
        HarnessSharedInstructionTrustRecord(
          scope: scope, file: .claudeMd, digestSHA256: Self.digest1,
          trustedAt: HarnessConfigPersistence.date(1)),
      ],
      "チーム共有ファイルの行だけをダイジェストと信頼時刻ごと引き継ぐ")
    migrated.close()
    try assertV3Tables(folder: folder)
  }

  /// v1 の DB は v2 を経て v3 へ移り、単一の役割割り当て 2 表を撤去し、チーム共有ファイルの信頼記録を引き継ぐ。
  func testV1DatabaseMigratesToV3KeepingExistingTables() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("migrate-v1/config", isDirectory: true)
    let dirScope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/migrate"))
    let gitDir = try XCTUnwrap(HarnessGitCommonDir("/tmp/migrate/.git"))

    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setInstruction("global-note", scope: .global, at: Self.baseTime)
    try seed.setInstruction("repo-note", scope: .repository(gitDir), at: Self.baseTime)
    try seed.setInstruction("ws-note", scope: .workspace(Self.wsA), at: Self.baseTime)
    try seed.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .global, at: Self.baseTime)
    try seed.setSharedInstructionPolicy(
      .cliNative, file: .agentsMd, agent: .claude, scope: .repository(dirScope), at: Self.baseTime)
    let before = seed.snapshot()
    seed.close()

    try downgradeToV2(folder: folder, scope: dirScope)
    try downgradeV2ToV1(folder: folder)

    let migrated = HarnessConfigStore.open(folder: folder)
    XCTAssertTrue(migrated.isAvailable)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "v1 は退避せず移行する")
    let after = migrated.snapshot()
    XCTAssertEqual(after.instructions, before.instructions, "ローカル指示とチーム共有方針を保つ")
    XCTAssertEqual(after.fallback, .empty, "旧割り当ては新しい優先順へ移さない")
    XCTAssertEqual(after.extensions, .empty)
    XCTAssertEqual(
      migrated.sharedInstructionTrustRecords().map(\.file), [.agentsMd, .claudeMd],
      "チーム共有ファイルの信頼記録を引き継ぐ")
    migrated.close()
    try assertV3Tables(folder: folder)
  }

  private func assertV3Tables(folder: URL) throws {
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let tables = Set(
      try raw.select("SELECT name FROM sqlite_master WHERE type = 'table'", []) {
        $0.text(at: 0) ?? ""
      })
    XCTAssertFalse(tables.contains("repository_trust"), "旧信頼記録の表は残さない")
    XCTAssertFalse(tables.contains("global_role_assignments"))
    XCTAssertFalse(tables.contains("workspace_role_assignments"))
    XCTAssertTrue(
      tables.isSuperset(of: [
        "shared_instruction_trust", "trusted_repositories", "global_disabled_plugins",
        "workspace_plugin_states", "global_fallback_priority", "workspace_fallback_priorities",
        "global_role_fallback_priorities", "workspace_role_fallback_priorities",
        "last_manual_selection", "last_manual_cli_models", "reserved_quota_pools",
      ]))
    XCTAssertEqual(try raw.select("PRAGMA user_version", []) { $0.int(at: 0) }, [3])
  }

  /// 新しく作った v3 の DB を、v2 の構成（旧信頼記録の表あり・新 4 表なし）へ戻し、旧信頼記録の 4 種の行を入れる。
  private func downgradeToV2(folder: URL, scope: HarnessRepositoryScope) throws {
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let kind = scope.kind.rawValue
    let path = scope.path
    try raw.exec(
      """
      DROP TABLE shared_instruction_trust;
      DROP TABLE trusted_repositories;
      DROP TABLE global_disabled_plugins;
      DROP TABLE workspace_plugin_states;
      \(Self.legacyTrustSchema)
      INSERT INTO repository_trust VALUES
        ('\(kind)', '\(path)', 'instruction_file', 'CLAUDE.md', '\(Self.digest1)', 1),
        ('\(kind)', '\(path)', 'instruction_file', 'AGENTS.md', '\(Self.digest2)', 2),
        ('\(kind)', '\(path)', 'skill', 'review', '\(Self.digest1)', 3),
        ('\(kind)', '\(path)', 'role', 'writer', '\(Self.digest2)', 4);
      PRAGMA user_version = 2;
      """)
  }

  /// v2 の構成を v1 の構成（役割割り当て 2 表あり・フォールバック関連 7 表なし）へ戻して行を入れる。
  private func downgradeV2ToV1(folder: URL) throws {
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    try raw.exec(
      """
      DROP TABLE global_fallback_priority;
      DROP TABLE workspace_fallback_priorities;
      DROP TABLE global_role_fallback_priorities;
      DROP TABLE workspace_role_fallback_priorities;
      DROP TABLE last_manual_selection;
      DROP TABLE last_manual_cli_models;
      DROP TABLE reserved_quota_pools;
      CREATE TABLE global_role_assignments (
        role_name TEXT PRIMARY KEY CHECK (length(role_name) > 0),
        agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
        model TEXT CHECK (model IS NULL OR length(model) > 0),
        updated_at INTEGER NOT NULL
      ) STRICT;
      CREATE TABLE workspace_role_assignments (
        workspace_id TEXT NOT NULL CHECK (length(workspace_id) = 36),
        role_name TEXT NOT NULL CHECK (length(role_name) > 0),
        agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
        model TEXT CHECK (model IS NULL OR length(model) > 0),
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (workspace_id, role_name)
      ) STRICT;
      INSERT INTO global_role_assignments VALUES ('reviewer', 'codex', 'gpt-5.4', 0);
      INSERT INTO workspace_role_assignments
        VALUES ('\(Self.wsA.uuidString)', 'reviewer', 'claude', NULL, 0);
      PRAGMA user_version = 1;
      """)
  }
}
