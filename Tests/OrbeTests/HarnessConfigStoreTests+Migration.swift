import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConfigStoreTests {
  private static let v7Tables: Set<String> = [
    "global_instructions", "repository_instructions", "workspace_instructions",
    "global_shared_instruction_policies", "repository_shared_instruction_policies",
    "shared_instruction_trust", "trusted_repositories", "global_disabled_plugins",
    "workspace_plugin_states", "global_fallback_priority", "last_manual_selection",
    "last_manual_cli_models", "reserved_quota_pools", "default_efforts", "registered_plugins",
  ]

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

  private static let scopedFallbackSchema = """
    CREATE TABLE workspace_fallback_priorities (
      workspace_id TEXT PRIMARY KEY CHECK (length(workspace_id) = 36),
      entries_json TEXT NOT NULL CHECK (length(entries_json) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;
    CREATE TABLE global_role_fallback_priorities (
      role_name TEXT PRIMARY KEY CHECK (length(role_name) > 0),
      entries_json TEXT NOT NULL CHECK (length(entries_json) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;
    CREATE TABLE workspace_role_fallback_priorities (
      workspace_id TEXT NOT NULL CHECK (length(workspace_id) = 36),
      role_name TEXT NOT NULL CHECK (length(role_name) > 0),
      entries_json TEXT NOT NULL CHECK (length(entries_json) > 0),
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (workspace_id, role_name)
    ) STRICT;
    """

  func testV6DatabaseMigratesToV7KeepingEveryTableAndAcceptingRegistrations() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("migrate-v6/config", isDirectory: true)
    let gitDir = try XCTUnwrap(HarnessGitCommonDir("/tmp/migrate/.git"))
    let scope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/migrate/.git"))
    let seed = HarnessConfigStore.open(folder: folder)
    for note in [HarnessInstructionScope.global, .repository(gitDir), .workspace(Self.wsA)] {
      try seed.setInstruction("note", scope: note, at: Self.baseTime)
    }
    for policyScope in [HarnessSharedPolicyScope.global, .repository(scope)] {
      try seed.setSharedInstructionPolicy(
        .orbeAppend, file: .claudeMd, agent: .codex, scope: policyScope, at: Self.baseTime)
    }
    try seed.setSharedInstructionTrust(scope: scope, file: .claudeMd, digestSHA256: Self.digest1)
    try seed.setRepositoryTrust(scope: scope, at: Self.baseTime)
    try seed.setPluginEnabled(false, for: "tools", scope: .global)
    try seed.setPluginEnabled(true, for: "tools", scope: .workspace(Self.wsA))
    try seed.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")])
    try seed.recordManualSelection(kind: .codex, model: "gpt-5.4")
    try seed.setPoolReserved(true, kind: .claude, poolId: "plan")
    try seed.setDefaultEffort("xhigh", kind: .claude, model: "claude-opus-4-6")
    let before = seed.snapshot()
    seed.close()
    try downgradeToV6(folder: folder)

    let migrated = HarnessConfigStore.open(folder: folder)
    XCTAssertTrue(migrated.isAvailable)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "v6 は退避せず移行する")
    XCTAssertEqual(migrated.snapshot(), before)
    XCTAssertEqual(migrated.defaultEfforts, [.claude: ["claude-opus-4-6": "xhigh"]])
    try migrated.saveRegisteredPlugin(
      HarnessRegisteredPlugin(
        id: "tools", source: .local(path: "/tmp/tools"), registeredAt: Self.baseTime,
        updatedAt: Self.baseTime))
    migrated.close()
    try assertV7Tables(folder: folder)
  }

  func testV5DatabaseMigratesToV7KeepingNotesAndAcceptingDefaultEfforts() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("migrate-v5/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setInstruction("ws-note", scope: .workspace(Self.wsA), at: Self.baseTime)
    try seed.setGlobalFallbackPriority([
      HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6", note: "設計・複雑な調査"),
      HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4"),
    ])
    try seed.recordManualSelection(kind: .codex, model: "gpt-5.4")
    try seed.setPoolReserved(true, kind: .claude, poolId: "plan")
    let before = seed.snapshot()
    seed.close()
    try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
      .exec("DROP TABLE registered_plugins; DROP TABLE default_efforts; PRAGMA user_version = 5")

    let migrated = HarnessConfigStore.open(folder: folder)
    XCTAssertTrue(migrated.isAvailable)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "v5 は退避せず移行する")
    XCTAssertEqual(migrated.snapshot(), before)
    XCTAssertEqual(migrated.defaultEfforts, [:])
    try migrated.setDefaultEffort("xhigh", kind: .claude, model: "claude-opus-4-6")
    migrated.close()
    try assertV7Tables(folder: folder)

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(reopened.snapshot(), before)
    XCTAssertEqual(reopened.defaultEfforts, [.claude: ["claude-opus-4-6": "xhigh"]])
  }

  func testV4DatabaseMigratesToV7KeepingEveryRow() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("migrate-v4/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setInstruction("ws-note", scope: .workspace(Self.wsA), at: Self.baseTime)
    try seed.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")])
    let before = seed.snapshot()
    seed.close()
    try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
      .exec("DROP TABLE registered_plugins; DROP TABLE default_efforts; PRAGMA user_version = 4")

    let migrated = HarnessConfigStore.open(folder: folder)
    XCTAssertTrue(migrated.isAvailable)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "v4 は退避せず移行する")
    XCTAssertEqual(migrated.snapshot(), before)
    migrated.close()
    try assertV7Tables(folder: folder)
  }

  func testV3DatabaseMigratesToV7KeepingAppWideStateAndDroppingScopedPriorities() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("migrate-v3/config", isDirectory: true)
    let scope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/migrate/.git"))

    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setInstruction("ws-note", scope: .workspace(Self.wsA), at: Self.baseTime)
    try seed.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")])
    try seed.recordManualSelection(kind: .codex, model: "gpt-5.4")
    try seed.setPoolReserved(true, kind: .claude, poolId: "plan")
    try seed.setPluginEnabled(false, for: "tools", scope: .workspace(Self.wsA))
    try seed.setRepositoryTrust(scope: scope)
    let before = seed.snapshot()
    seed.close()

    try downgradeToV3(folder: folder)

    let migrated = HarnessConfigStore.open(folder: folder)
    XCTAssertTrue(migrated.isAvailable)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "v3 は退避せず移行する")
    XCTAssertEqual(migrated.snapshot(), before, "全体優先順・手動選択・温存・プラグイン状態・信頼・指示を保つ")
    migrated.close()
    try assertV7Tables(folder: folder)
  }

  func testV3DatabaseMissingAPriorityTableIsLeftUntouchedAndUnused() throws {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "migrate-broken-v3/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")])
    seed.close()
    try downgradeToV3(folder: folder)
    let url = folder.appendingPathComponent("db.sqlite")
    try SQLiteDatabase(url: url).exec("DROP TABLE global_role_fallback_priorities")

    let refused = HarnessConfigStore.open(folder: folder)
    XCTAssertFalse(refused.isAvailable)
    refused.close()

    XCTAssertEqual(try quarantinedNames(for: folder), [])
    let raw = try SQLiteDatabase(url: url)
    XCTAssertEqual(try raw.select("PRAGMA user_version", []) { $0.int(at: 0) }, [3])
    for table in ["global_fallback_priority", "workspace_role_fallback_priorities"] {
      XCTAssertEqual(
        try raw.select("SELECT COUNT(*) FROM \(table)", []) { $0.int(at: 0) }, [1],
        "\(table) の行は原本に残る")
    }
  }

  func testV2DatabaseMigratesToV7CarryingOnlySharedInstructionTrust() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("migrate-v2/config", isDirectory: true)
    let scope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/migrate/.git"))

    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setInstruction("global-note", scope: .global, at: Self.baseTime)
    try seed.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .global, at: Self.baseTime)
    try seed.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")])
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
          trustedAt: Date(millisSince1970: 2)),
        HarnessSharedInstructionTrustRecord(
          scope: scope, file: .claudeMd, digestSHA256: Self.digest1,
          trustedAt: Date(millisSince1970: 1)),
      ],
      "チーム共有ファイルの行だけをダイジェストと信頼時刻ごと引き継ぐ")
    migrated.close()
    try assertV7Tables(folder: folder)
  }

  func testV1DatabaseMigratesToV7KeepingExistingTables() throws {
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
    try assertV7Tables(folder: folder)
  }

  private func assertV7Tables(folder: URL) throws {
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let tables = Set(
      try raw.select("SELECT name FROM sqlite_master WHERE type = 'table'", []) {
        $0.text(at: 0) ?? ""
      })
    XCTAssertEqual(tables, Self.v7Tables)
    XCTAssertEqual(try raw.select("PRAGMA user_version", []) { $0.int(at: 0) }, [7])
  }

  private func downgradeToV6(folder: URL) throws {
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    try raw.exec("DROP TABLE registered_plugins; PRAGMA user_version = 6")
    for table in Self.v7Tables.subtracting(["registered_plugins"]) {
      XCTAssertNotEqual(
        try raw.select("SELECT COUNT(*) FROM \(table)", []) { $0.int(at: 0) }, [0],
        "\(table) に行が無いと、残ったことを確かめられない")
    }
  }

  private func downgradeToV3(folder: URL) throws {
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let chain = #"[{"agent":"codex","model":"gpt-5.4"}]"#
    try raw.exec(
      """
      DROP TABLE registered_plugins;
      DROP TABLE default_efforts;
      \(Self.scopedFallbackSchema)
      INSERT INTO workspace_fallback_priorities VALUES ('\(Self.wsA.uuidString)', '[]', 0);
      INSERT INTO global_role_fallback_priorities VALUES ('reviewer', '\(chain)', 0);
      INSERT INTO workspace_role_fallback_priorities
        VALUES ('\(Self.wsA.uuidString)', 'reviewer', '\(chain)', 0);
      PRAGMA user_version = 3;
      """)
  }

  private func downgradeToV2(folder: URL, scope: HarnessRepositoryScope) throws {
    try downgradeToV3(folder: folder)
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
