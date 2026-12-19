import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス設定 DB のローカル指示 3 層・チーム共有方針 2 層・`instruction_file` 信頼記録の
/// 永続往復、生 UTF-8 キー整合（NFC/NFD）、入力検証順、`deleteWorkspaceData` 原子回収、
/// 起動時 FS 非依存全列検証（旧 3 表スキーマ退避含む）、および障害時キャッシュ全消去を守る。
extension HarnessConfigStoreTests {
  /// ローカル指示 3 層は原本（CRLF・前後空白）を保持して往復し、Unicode `White_Space` 固定集合のみの
  /// 保存は行削除となり、NFC/NFD 混在 `commonDir` を生 UTF-8 バイト列で独立保持して再オープンでも退避しない。
  func testInstructionsRoundTripDeletesWhitespaceOnlyAndIsolatesNfcNfd() throws {
    let nfcDir = try XCTUnwrap(HarnessGitCommonDir("/tmp/\u{304C}/.git"))
    let nfdDir = try XCTUnwrap(HarnessGitCommonDir("/tmp/\u{304B}\u{3099}/.git"))
    XCTAssertNotEqual(nfcDir, nfdDir, "NFC/NFD は生 UTF-8 で別キー")

    let folder = TestScratch.caseDir.appendingPathComponent("inst-rt/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    let rawGlobal = "  line1\r\nline2\r  "
    try store.setInstruction(rawGlobal, scope: .global, at: Self.baseTime)
    try store.setInstruction("nfc-body", scope: .repository(nfcDir))
    try store.setInstruction("nfd-body", scope: .repository(nfdDir))
    try store.setInstruction(" \u{0301}", scope: .workspace(Self.wsA))
    try store.setInstruction("\u{FEFF}", scope: .workspace(Self.wsB))

    XCTAssertEqual(store.instruction(scope: .global), rawGlobal, "DB へは原本を保持")
    XCTAssertEqual(store.instruction(scope: .repository(nfcDir)), "nfc-body")
    XCTAssertEqual(store.instruction(scope: .repository(nfdDir)), "nfd-body")
    XCTAssertEqual(store.instruction(scope: .workspace(Self.wsA)), " \u{0301}", "結合文字は非空白")
    XCTAssertEqual(store.instruction(scope: .workspace(Self.wsB)), "\u{FEFF}", "BOM は非 White_Space")
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(for: folder), [], "NFC/NFD 共存と単独 BOM で誤退避しない")
    XCTAssertEqual(reopened.instruction(scope: .global), rawGlobal)
    XCTAssertEqual(reopened.instruction(scope: .repository(nfcDir)), "nfc-body")
    XCTAssertEqual(reopened.instruction(scope: .repository(nfdDir)), "nfd-body")
    XCTAssertEqual(
      reopened.instruction(scope: .workspace(Self.wsB)).map { Array($0.utf8) },
      Array("\u{FEFF}".utf8), "単独 BOM が再オープンで剥離されず保持される")
    try reopened.setInstruction("\u{200B}", scope: .workspace(Self.wsB))
    XCTAssertEqual(
      reopened.instruction(scope: .workspace(Self.wsB)), "\u{200B}", "ZWSP は非 White_Space")

    // Unicode White_Space（ASCII・全角・NBSP・行区切り）のみの保存は行削除として扱う。
    try reopened.setInstruction(" \t\r\n\u{0085}\u{00A0}\u{2028}\u{3000}", scope: .global)
    XCTAssertNil(reopened.instruction(scope: .global))
    XCTAssertFalse(try reopened.removeInstruction(scope: .global), "削除済みなら false")
    XCTAssertTrue(try reopened.removeInstruction(scope: .repository(nfdDir)))
    XCTAssertNil(reopened.instruction(scope: .repository(nfdDir)))
    XCTAssertEqual(reopened.instruction(scope: .repository(nfcDir)), "nfc-body")
    reopened.close()

    let afterDelete = HarnessConfigStore.open(folder: folder)
    defer { afterDelete.close() }
    XCTAssertNil(afterDelete.instruction(scope: .global))
    XCTAssertNil(afterDelete.instruction(scope: .repository(nfdDir)))
    XCTAssertEqual(afterDelete.instruction(scope: .repository(nfcDir)), "nfc-body")
  }

  /// チーム共有方針の解決順（repo 上書き → global → default `cli-native`）、外側辞書キー除去、
  /// NFC/NFD 独立、および `instruction_file` 信頼記録の往復とファイル名検証を守る。
  func testSharedPoliciesResolutionCleanupAndInstructionFileTrust() throws {
    let nfcScope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/\u{304C}/.git"))
    let nfdScope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/\u{304B}\u{3099}/.git"))
    let dirScope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/\u{304C}/.git"))
    let folder = TestScratch.caseDir.appendingPathComponent("pol-rt/config", isDirectory: true)

    let store = HarnessConfigStore.open(folder: folder)
    XCTAssertEqual(
      store.resolveSharedInstructionPolicy(file: .claudeMd, agent: .claude, scope: nfcScope),
      .defaultPolicy)

    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .global)
    try store.setSharedInstructionPolicy(
      .cliNative, file: .claudeMd, agent: .codex, scope: .repository(nfcScope))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .agentsMd, agent: .claude, scope: .repository(nfdScope))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .agentsMd, agent: .codex, scope: .repository(dirScope))

    let overridden = store.resolveSharedInstructionPolicy(
      file: .claudeMd, agent: .codex, scope: nfcScope)
    XCTAssertEqual(overridden.mode, .cliNative)
    XCTAssertEqual(overridden.source, .repositoryOverride(nfcScope))
    XCTAssertEqual(overridden.globalMode, .orbeAppend)
    XCTAssertEqual(overridden.repositoryOverride, .cliNative)

    let unresolved = store.resolveSharedInstructionPolicy(
      file: .claudeMd, agent: .codex, scope: nil)
    XCTAssertEqual(unresolved.mode, .orbeAppend)
    XCTAssertEqual(unresolved.source, .global)
    XCTAssertNil(unresolved.repositoryOverride)
    XCTAssertEqual(
      store.resolveSharedInstructionPolicy(file: .agentsMd, agent: .claude, scope: nfcScope).mode,
      .cliNative, "NFD 上書きは NFC へ漏れない")
    XCTAssertEqual(
      store.resolveSharedInstructionPolicy(file: .agentsMd, agent: .codex, scope: dirScope).source,
      .repositoryOverride(dirScope), "directory スコープも個別上書きできる")
    XCTAssertEqual(
      store.resolveSharedInstructionPolicy(file: .agentsMd, agent: .codex, scope: nfcScope).mode,
      .cliNative, "directory と git は同名パスでも独立")

    try assertInstructionFileTrust(in: store, scope: nfcScope)
    try assertRemoveAndReopenSharedPolicies(
      store: store, folder: folder, nfcScope: nfcScope, nfdScope: nfdScope, dirScope: dirScope)
  }

  private func assertRemoveAndReopenSharedPolicies(
    store: HarnessConfigStore, folder: URL, nfcScope: HarnessRepositoryScope,
    nfdScope: HarnessRepositoryScope, dirScope: HarnessRepositoryScope
  ) throws {
    XCTAssertTrue(
      try store.removeSharedInstructionPolicy(
        file: .claudeMd, agent: .codex, scope: .repository(nfcScope)))
    XCTAssertFalse(
      try store.removeSharedInstructionPolicy(
        file: .claudeMd, agent: .codex, scope: .repository(nfcScope)))
    XCTAssertNil(
      store.snapshot().instructions.repositorySharedPolicies[nfcScope],
      "最後の 1 件削除で外側キーも除去する")
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(for: folder), [])
    XCTAssertEqual(
      reopened.sharedInstructionPolicy(file: .claudeMd, agent: .codex, scope: .global), .orbeAppend)
    XCTAssertEqual(
      reopened.sharedInstructionPolicy(
        file: .agentsMd, agent: .claude, scope: .repository(nfdScope)),
      .orbeAppend)
    XCTAssertEqual(
      reopened.sharedInstructionPolicy(
        file: .agentsMd, agent: .codex, scope: .repository(dirScope)),
      .orbeAppend)
    XCTAssertEqual(reopened.trustRecords().map(\.name), ["AGENTS.md", "CLAUDE.md", "lint"])
  }

  private func assertInstructionFileTrust(
    in store: HarnessConfigStore, scope: HarnessRepositoryScope
  ) throws {
    try store.setTrust(
      scope: scope, kind: .instructionFile, name: "CLAUDE.md", digestSHA256: Self.digest1)
    try store.setTrust(
      scope: scope, kind: .instructionFile, name: "AGENTS.md", digestSHA256: Self.digest2)
    try store.setTrust(scope: scope, kind: .skill, name: "lint", digestSHA256: Self.digest1)
    for invalidName in ["claude.md", "README.md", "review", ""] {
      assertStoreError(
        try store.setTrust(
          scope: scope, kind: .instructionFile, name: invalidName, digestSHA256: Self.digest1),
        .invalidTargetName(invalidName))
    }
  }

  /// 書込検証順（利用可否 → UTF-8 1 MiB 上限 → NUL 禁止 → 空白削除）と、
  /// `deleteWorkspaceData` の役割の優先順・workspace 固有指示の 1 TX 同時回収および失敗時ロールバックを守る。
  func testInstructionValidationOrderAndAtomicWorkspaceDeletion() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("val-del/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()

    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    defer { store.close() }

    try store.setInstruction("keep-me", scope: .global)
    let maxBytes = HarnessInstructionText.maxBytes
    let exactMulti = String(repeating: "あ", count: maxBytes / 3)
    try store.setInstruction(exactMulti, scope: .workspace(Self.wsB))
    XCTAssertEqual(store.instruction(scope: .workspace(Self.wsB)), exactMulti)

    assertStoreError(
      try store.setInstruction(String(repeating: " ", count: maxBytes + 1), scope: .global),
      .instructionTooLarge(maxBytes: maxBytes))
    assertStoreError(
      try store.setInstruction(exactMulti + "い", scope: .global),
      .instructionTooLarge(maxBytes: maxBytes))
    assertStoreError(
      try store.setInstruction("  \0  ", scope: .global),
      .invalidInstructionContent("NUL バイトは使用できません。"))
    XCTAssertEqual(store.instruction(scope: .global), "keep-me", "検証失敗は既存指示を消さない")

    let reviewerChain = [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")]
    try store.setRoleFallbackPriority(reviewerChain, for: "reviewer", scope: .workspace(Self.wsA))
    try store.setInstruction("ws-a-note", scope: .workspace(Self.wsA))
    try raw.exec(
      """
      CREATE TRIGGER block_ws_inst_del BEFORE DELETE ON workspace_instructions
      BEGIN SELECT RAISE(ABORT, 'blocked'); END;
      """)
    XCTAssertThrowsError(try store.deleteWorkspaceData(workspaceId: Self.wsA))
    XCTAssertEqual(
      store.snapshot().fallback.workspaceRoleChains[Self.wsA]?["reviewer"], reviewerChain,
      "失敗時は役割の優先順キャッシュを維持")
    let remainingRoles = try raw.select(
      "SELECT COUNT(*) FROM workspace_role_fallback_priorities WHERE workspace_id = ?",
      [.text(Self.wsA.uuidString)]
    ) { $0.int(at: 0) }.first
    XCTAssertEqual(remainingRoles, 1, "同一 TX ロールバックで DB 側の優先順も残る")

    try raw.exec("DROP TRIGGER block_ws_inst_del;")
    XCTAssertEqual(try store.deleteWorkspaceData(workspaceId: Self.wsA), 2)
    XCTAssertEqual(try store.deleteWorkspaceData(workspaceId: Self.wsA), 0)
    XCTAssertNil(store.instruction(scope: .workspace(Self.wsA)))
    XCTAssertNil(store.snapshot().fallback.workspaceRoleChains[Self.wsA])
    XCTAssertEqual(store.instruction(scope: .workspace(Self.wsB)), exactMulti, "他 workspace 無傷")

    store.close()
    XCTAssertThrowsError(
      try store.setInstruction(String(repeating: "x", count: maxBytes + 1), scope: .global)
    ) { error in
      guard case HarnessConfigStoreError.databaseUnavailable = error else {
        return XCTFail("閉鎖中はサイズ検査より先に databaseUnavailable: \(error)")
      }
    }
  }

  /// 新規 5 表・`instruction_file` の起動時全列検証違反は退避再作成され、表が v1 と食い違う v1 の DB は
  /// 移行せず原本を変更しないまま使用せず、不在パスの健全データは維持され、運転中破損で指示・方針キャッシュが空になることを守る。
  func testInstructionStartupViolationsLegacySchemaAndFailClosedCaches() throws {
    let oversized = String(repeating: "a", count: HarnessInstructionText.maxBytes + 1)
    let violations: [(String, String)] = [
      ("global-ws-only", "INSERT INTO global_instructions VALUES (1, ' \t\n\u{3000} ', 1)"),
      ("global-too-large", "INSERT INTO global_instructions VALUES (1, '\(oversized)', 1)"),
      ("global-nul", "INSERT INTO global_instructions VALUES (1, 'a' || char(0) || 'b', 1)"),
      ("repo-private", "INSERT INTO repository_instructions VALUES ('/private/tmp/r', 'ok', 1)"),
      ("repo-dotdot", "INSERT INTO repository_instructions VALUES ('/tmp/../r', 'ok', 1)"),
      (
        "ws-lower-uuid",
        "INSERT INTO workspace_instructions VALUES ('11111111-1111-4111-8111-11111111111a', 'ok', 1)"
      ),
      (
        "trust-bad-file",
        "INSERT INTO repository_trust VALUES "
          + "('directory', '/tmp/x', 'instruction_file', 'claude.md', '\(Self.digest1)', 1)"
      ),
      (
        "policy-bad-mode",
        "PRAGMA ignore_check_constraints = ON; "
          + "INSERT INTO global_shared_instruction_policies VALUES ('CLAUDE.md', 'claude', 'bad', 1)"
      ),
      (
        "repo-policy-bad-dir",
        "INSERT INTO repository_shared_instruction_policies VALUES "
          + "('git', '/private/var/r', 'CLAUDE.md', 'claude', 'orbe-append', 1)"
      ),
    ]
    for (label, sql) in violations {
      try assertViolationQuarantined(label: label, sql: sql)
    }

    try assertMismatchedV1SchemaIsLeftUntouched()
    try assertRuntimeCorruptionAndCloseClearInstructionCaches()
  }

  private func assertViolationQuarantined(label: String, sql: String) throws {
    let harnessDir = TestScratch.caseDir.appendingPathComponent("iq-\(label)", isDirectory: true)
    let configFolder = harnessDir.appendingPathComponent("config", isDirectory: true)
    let convSentinel = harnessDir.appendingPathComponent("conversations/sentinel")
    try FileManager.default.createDirectory(
      at: convSentinel.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: convSentinel)

    let seed = HarnessConfigStore.open(folder: configFolder)
    seed.close()
    do {
      let raw = try SQLiteDatabase(url: configFolder.appendingPathComponent("db.sqlite"))
      try raw.exec(sql)
    }
    let recovered = HarnessConfigStore.open(folder: configFolder)
    defer { recovered.close() }
    XCTAssertTrue(recovered.isAvailable, "\(label): 空 DB で再作成")
    XCTAssertEqual(recovered.snapshot().instructions, .empty, "\(label): 違反指示は非復元")
    XCTAssertEqual(try quarantinedNames(for: configFolder).count, 1, "\(label): 退避 1 件")
    XCTAssertEqual(try Data(contentsOf: convSentinel), Data("keep".utf8), "\(label): 会話 DB 無傷")
  }

  /// 表が v1 と食い違う v1 の DB は移行に失敗し、退避も作り直しもせず、原本を変更しないまま使用しない。
  private func assertMismatchedV1SchemaIsLeftUntouched() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("legacy-u4/config", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    do {
      let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
      try raw.exec(
        """
        PRAGMA user_version = 1;
        CREATE TABLE repository_trust (
          repo_scope_kind TEXT NOT NULL CHECK (repo_scope_kind IN ('git', 'directory')),
          repo_scope_path TEXT NOT NULL CHECK (length(repo_scope_path) > 0),
          target_kind TEXT NOT NULL CHECK (target_kind IN ('skill', 'role')),
          target_name TEXT NOT NULL CHECK (length(target_name) > 0),
          digest_sha256 TEXT NOT NULL CHECK (length(digest_sha256) = 64),
          trusted_at INTEGER NOT NULL,
          PRIMARY KEY (repo_scope_kind, repo_scope_path, target_kind, target_name)
        ) STRICT;
        CREATE TABLE global_role_assignments (
          role_name TEXT PRIMARY KEY CHECK (length(role_name) > 0),
          agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
          model TEXT,
          updated_at INTEGER NOT NULL
        ) STRICT;
        CREATE TABLE workspace_role_assignments (
          workspace_id TEXT NOT NULL CHECK (length(workspace_id) = 36),
          role_name TEXT NOT NULL CHECK (length(role_name) > 0),
          agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
          model TEXT,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (workspace_id, role_name)
        ) STRICT;
        """)
    }
    let refused = HarnessConfigStore.open(folder: folder)
    defer { refused.close() }
    XCTAssertFalse(refused.isAvailable, "表が v1 と食い違う DB は使わない")
    XCTAssertEqual(try quarantinedNames(for: folder), [], "移行の失敗では退避しない")
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    XCTAssertEqual(
      try raw.select("PRAGMA user_version", []) { $0.int(at: 0) }, [1], "原本の版を動かさない")
  }

  private func assertRuntimeCorruptionAndCloseClearInstructionCaches() throws {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "inst-corrupt/config", isDirectory: true)
    let missingDir = try XCTUnwrap(HarnessGitCommonDir("/nonexistent/orbe/repo/.git"))
    let missingScope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir(missingDir.path))
    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setInstruction("global-note", scope: .global)
    try seed.setInstruction("repo-note", scope: .repository(missingDir))
    try seed.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .repository(missingScope))
    let locked = HarnessConfigStore.open(folder: folder)
    XCTAssertNil(locked.instruction(scope: .global))
    XCTAssertEqual(
      locked.resolveSharedInstructionPolicy(
        file: .claudeMd, agent: .claude, scope: missingScope),
      .defaultPolicy)
    seed.close()
    XCTAssertNil(seed.instruction(scope: .global), "close で指示キャッシュ消去")
    XCTAssertNil(
      seed.sharedInstructionPolicy(
        file: .claudeMd, agent: .claude, scope: .repository(missingScope)),
      "close で方針キャッシュ消去")

    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    var faults: [String] = []
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)),
      onFault: { faults.append($0) })
    XCTAssertEqual(store.instruction(scope: .repository(missingDir)), "repo-note", "不在パスでも復元")

    let size =
      (try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try raw.exec("PRAGMA shrink_memory;")

    XCTAssertThrowsError(try store.setInstruction("after-corrupt", scope: .global))
    XCTAssertFalse(store.isAvailable)
    XCTAssertNil(store.instruction(scope: .global))
    XCTAssertNil(store.instruction(scope: .repository(missingDir)))
    XCTAssertEqual(
      store.resolveSharedInstructionPolicy(
        file: .claudeMd, agent: .claude, scope: missingScope),
      .defaultPolicy)
    XCTAssertEqual(store.snapshot().instructions, .empty)
    XCTAssertEqual(faults.count, 1)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "運転中は退避しない")
  }
}
