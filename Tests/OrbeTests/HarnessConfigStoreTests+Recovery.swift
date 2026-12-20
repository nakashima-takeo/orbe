import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス設定 DB の起動時 FS 非依存全列検証・`config-broken-*` 退避分離・排他ロック・
/// 非破損ロールバック・運転中破損の fail-closed キャッシュ消去と `onFault` 1 回通知を守る。
extension HarnessConfigStoreTests {
  /// 起動時全列検証に違反する行（ラベルと、空 DB へ流し込む SQL）。
  private static var startupViolations: [(String, String)] {
    [
      (
        "private-prefix",
        "INSERT INTO shared_instruction_trust VALUES ('directory', '/private/tmp/x', 'CLAUDE.md', '\(Self.digest1)', 1)"
      ),
      (
        "dotdot-path",
        "INSERT INTO shared_instruction_trust VALUES ('git', '/tmp/../x', 'CLAUDE.md', '\(Self.digest1)', 1)"
      ),
      (
        "upper-digest",
        "INSERT INTO shared_instruction_trust VALUES "
          + "('directory', '/tmp/x', 'AGENTS.md', '\(String(repeating: "A", count: 64))', 1)"
      ),
      (
        "trusted-repository-dotdot-path",
        "INSERT INTO trusted_repositories VALUES ('directory', '/tmp/../x', 1)"
      ),
      (
        "bad-global-plugin-name",
        "INSERT INTO global_disabled_plugins VALUES ('Bad', 1)"
      ),
      (
        "bad-workspace-plugin-name",
        "INSERT INTO workspace_plugin_states VALUES "
          + "('11111111-1111-4111-8111-111111111111', 'a:b', 0, 1)"
      ),
      (
        "lower-uuid-plugin-state",
        "INSERT INTO workspace_plugin_states VALUES "
          + "('11111111-1111-4111-8111-11111111111a', 'tools', 1, 1)"
      ),
      (
        "bad-role-name",
        "INSERT INTO global_role_fallback_priorities VALUES "
          + "('BadRole', '[{\"agent\":\"claude\",\"model\":\"m\"}]', 1)"
      ),
      (
        "bidi-model",
        "INSERT INTO global_fallback_priority VALUES "
          + "(1, '[{\"agent\":\"claude\",\"model\":\"m\u{202E}x\"}]', 1)"
      ),
      (
        "empty-global-chain",
        "INSERT INTO global_fallback_priority VALUES (1, '[]', 1)"
      ),
      (
        "unknown-entry-key",
        "INSERT INTO global_role_fallback_priorities VALUES "
          + "('worker', '[{\"agent\":\"claude\",\"model\":\"m\",\"extra\":1}]', 1)"
      ),
      (
        "duplicate-candidate",
        "INSERT INTO workspace_role_fallback_priorities VALUES "
          + "('11111111-1111-4111-8111-111111111111', 'worker', "
          + "'[{\"agent\":\"codex\",\"model\":\"m\"},{\"agent\":\"codex\",\"model\":\"m\"}]', 1)"
      ),
      (
        "lower-uuid",
        "INSERT INTO workspace_fallback_priorities VALUES "
          + "('11111111-1111-4111-8111-11111111111a', '[]', 1)"
      ),
      (
        "billing-pool-id",
        "INSERT INTO reserved_quota_pools VALUES ('claude', 'extra_usage', 1)"
      ),
      (
        "bidi-manual-model",
        "INSERT INTO last_manual_cli_models VALUES ('codex', 'g\u{202E}pt', 1)"
      ),
    ]
  }

  /// 起動時全列検証に違反する行があると `config-broken-*` へ退避して空 DB を再作成し、
  /// 兄弟 `conversations/` には触れない。
  func testStartupColumnViolationsQuarantineWithoutTouchingConversations() throws {
    for (label, sql) in Self.startupViolations {
      let harnessDir = TestScratch.caseDir.appendingPathComponent("q-\(label)", isDirectory: true)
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
      XCTAssertEqual(recovered.sharedInstructionTrustRecords(), [], "\(label): 違反データは復元されない")
      XCTAssertEqual(recovered.snapshot().extensions, .empty, "\(label): 違反データは復元されない")
      XCTAssertEqual(try quarantinedNames(for: configFolder).count, 1, "\(label): 退避 1 件")
      XCTAssertEqual(try Data(contentsOf: convSentinel), Data("keep".utf8), "\(label): 会話 DB 無傷")
    }
  }

  /// 起動時検証はファイルシステムを参照せず、不在パスや symlink に差し替わった正準パスでも誤退避しない。
  func testStartupValidationDoesNotQuarantineMissingOrSymlinkedCanonicalPaths() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("fs-indep/config", isDirectory: true)
    let realTarget = TestScratch.caseDir.appendingPathComponent("sym-target", isDirectory: true)
    let swapped = TestScratch.caseDir.appendingPathComponent("swapped-repo")
    try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: swapped.path, withDestinationPath: realTarget.path)

    let normalizedSwapped = swapped.path.replacingOccurrences(of: "/private/var/", with: "/var/")
      .replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
    let missingScope = try XCTUnwrap(HarnessRepositoryScope.directory("/nonexistent/orbe/repo"))
    let symlinkScope = try XCTUnwrap(HarnessRepositoryScope.directory(normalizedSwapped))

    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setSharedInstructionTrust(
      scope: missingScope, file: .claudeMd, digestSHA256: Self.digest1)
    try seed.setRepositoryTrust(scope: symlinkScope)
    seed.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(for: folder), [], "健全 DB を誤退避しない")
    XCTAssertEqual(
      reopened.trustedSharedInstructionDigest(scope: missingScope, file: .claudeMd), Self.digest1)
    XCTAssertTrue(reopened.isRepositoryTrusted(scope: symlinkScope))
  }

  /// 排他ロック中は 2 つ目の接続を退避せず拒否し、`close()` はキャッシュを空にしてロックを解放する。
  func testExclusiveLockRefusesSecondStoreAndCloseClearsCachesIdempotently() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("lock/config", isDirectory: true)
    let scope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/locked"))
    var faults: [String] = []

    let first = HarnessConfigStore.open(folder: folder, onFault: { faults.append($0) })
    try first.setSharedInstructionTrust(scope: scope, file: .claudeMd, digestSHA256: Self.digest1)

    let second = HarnessConfigStore.open(folder: folder)
    XCTAssertFalse(second.isAvailable, "排他ロック中は拒否")
    XCTAssertNil(second.trustedSharedInstructionDigest(scope: scope, file: .claudeMd))
    XCTAssertFalse(second.snapshot().isAvailable)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "ロック競合で退避しない")
    let refusedReason = second.unavailableReason
    second.close()
    XCTAssertEqual(second.unavailableReason, refusedReason, "拒否後の close は理由を上書きしない")
    XCTAssertThrowsError(
      try second.setSharedInstructionTrust(
        scope: scope, file: .claudeMd, digestSHA256: Self.digest2)
    ) { error in
      guard case HarnessConfigStoreError.databaseUnavailable = error else {
        return XCTFail("期待と異なるエラー: \(error)")
      }
    }

    first.close()
    first.close()
    XCTAssertFalse(first.isAvailable)
    XCTAssertEqual(first.sharedInstructionTrustRecords(), [], "close でキャッシュ全消去")
    XCTAssertEqual(faults, [], "明示 close は onFault を発火しない")

    let third = HarnessConfigStore.open(folder: folder)
    defer { third.close() }
    XCTAssertTrue(third.isAvailable, "close 後に再オープン可能")
    XCTAssertEqual(
      third.trustedSharedInstructionDigest(scope: scope, file: .claudeMd), Self.digest1)
  }

  /// 非破損のトランザクション失敗はメモリキャッシュを維持し `onFault` を鳴らさない。
  func testNonBrokenWriteFailurePreservesMemoryAndStaysAvailable() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("abort/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()

    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    var faults: [String] = []
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)),
      onFault: { faults.append($0) })
    let scope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/abort"))
    try store.setSharedInstructionTrust(scope: scope, file: .claudeMd, digestSHA256: Self.digest1)

    try raw.exec(
      """
      CREATE TRIGGER block_trust BEFORE UPDATE ON shared_instruction_trust
      BEGIN SELECT RAISE(ABORT, 'blocked'); END;
      """)
    XCTAssertThrowsError(
      try store.setSharedInstructionTrust(scope: scope, file: .claudeMd, digestSHA256: Self.digest2)
    ) { error in
      guard case HarnessConfigStoreError.operationFailed = error else {
        return XCTFail("期待と異なるエラー: \(error)")
      }
    }
    XCTAssertTrue(store.isAvailable)
    XCTAssertEqual(
      store.trustedSharedInstructionDigest(scope: scope, file: .claudeMd), Self.digest1)
    XCTAssertEqual(faults, [])
  }

  /// 運転中破損時は接続と信頼／プラグイン有効状態／優先順キャッシュを空にして `onFault` を 1 回だけ通知し、原本を退避しない。
  func testRuntimeCorruptionClearsCachesFaultsOnceWithoutQuarantine() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("corrupt/config", isDirectory: true)
    let scope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/corrupt"))
    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setSharedInstructionTrust(scope: scope, file: .claudeMd, digestSHA256: Self.digest1)
    try seed.setRepositoryTrust(scope: scope)
    try seed.setPluginEnabled(false, for: "tools", scope: .global)
    try seed.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "o3")], for: "r", scope: .global)
    seed.close()

    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    var faults: [String] = []
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)),
      onFault: { faults.append($0) })

    let size =
      (try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try raw.exec("PRAGMA shrink_memory;")

    XCTAssertThrowsError(
      try store.setSharedInstructionTrust(scope: scope, file: .agentsMd, digestSHA256: Self.digest2)
    ) { error in
      guard case HarnessConfigStoreError.operationFailed = error else {
        return XCTFail("初回は operationFailed: \(error)")
      }
    }
    XCTAssertFalse(store.isAvailable)
    XCTAssertNil(
      store.trustedSharedInstructionDigest(scope: scope, file: .claudeMd), "信頼キャッシュ消去")
    XCTAssertFalse(store.isRepositoryTrusted(scope: scope), "リポジトリ信頼キャッシュ消去")
    XCTAssertEqual(store.disabledPlugins(workspaceId: nil), [], "プラグイン有効状態キャッシュ消去")
    XCTAssertEqual(
      store.resolveRoleFallbackPriority(for: "r", workspaceId: nil).effectiveChain, [],
      "優先順キャッシュ消去")
    XCTAssertFalse(store.snapshot().isAvailable)
    XCTAssertEqual(faults.count, 1, "onFault は 1 回だけ発火")
    XCTAssertEqual(try quarantinedNames(for: folder), [], "運転中は退避せず次回起動へ委ねる")

    let faultReason = store.unavailableReason
    XCTAssertThrowsError(
      try store.setRoleFallbackPriority(
        [HarnessFallbackCandidate(kind: .claude, model: "m")], for: "x", scope: .global)
    ) { error in
      guard case HarnessConfigStoreError.databaseUnavailable = error else {
        return XCTFail("2 回目以降は databaseUnavailable: \(error)")
      }
    }
    XCTAssertEqual(faults.count, 1, "2 回目以降は onFault 非再発火")
    store.close()
    XCTAssertEqual(store.unavailableReason, faultReason)
  }
}
