import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス設定 DB の v1 → v2 移行と、フォールバック優先順・直近手動選択・プール温存の 7 表の契約——既存 6 表を
/// 無損失で保つ移行、単一の役割割り当ての撤去、CRUD と再オープン復元、workspace 削除時の掃除、WS の空上書きと
/// 継承の区別、直近選択の 2 表の整合——を守る。
///
/// 壊れると何が起きるか。更新後の初回起動でリポジトリ信頼やローカル指示が消える。WS の「フォールバックなし」の
/// 上書きがグローバル継承に化ける。削除した workspace の優先順が DB に残り続ける。溝切替で別 CLI のモデル記憶が
/// 消え、戻したときに直近のモデルが復元されない。
extension HarnessConfigStoreTests {
  private static let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
  private static let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")
  private static let gemini = HarnessFallbackCandidate(kind: .agy, model: "gemini-3-pro")

  /// v1 の DB は既存 6 表のデータを保ったまま v2 へ移り、単一の役割割り当て 2 表を撤去して新 7 表を空で作る。
  func testV1DatabaseMigratesToV2KeepingExistingTables() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("migrate-v1/config", isDirectory: true)
    let dirScope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/migrate"))
    let gitDir = try XCTUnwrap(HarnessGitCommonDir("/tmp/migrate/.git"))

    let seed = HarnessConfigStore.open(folder: folder)
    try seed.setTrust(
      scope: dirScope, kind: .skill, name: "review", digestSHA256: Self.digest1, at: Self.baseTime)
    try seed.setInstruction("global-note", scope: .global, at: Self.baseTime)
    try seed.setInstruction("repo-note", scope: .repository(gitDir), at: Self.baseTime)
    try seed.setInstruction("ws-note", scope: .workspace(Self.wsA), at: Self.baseTime)
    try seed.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .global, at: Self.baseTime)
    try seed.setSharedInstructionPolicy(
      .cliNative, file: .agentsMd, agent: .claude, scope: .repository(dirScope), at: Self.baseTime)
    let before = seed.snapshot()
    seed.close()

    try downgradeToV1(folder: folder)

    let migrated = HarnessConfigStore.open(folder: folder)
    XCTAssertTrue(migrated.isAvailable)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "v1 は退避せず移行する")
    let after = migrated.snapshot()
    XCTAssertEqual(after.trustRecords, before.trustRecords, "信頼記録を保つ")
    XCTAssertEqual(after.instructions, before.instructions, "ローカル指示とチーム共有方針を保つ")
    XCTAssertEqual(after.fallback, .empty, "旧割り当ては新しい優先順へ移さない")
    migrated.close()

    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    let tables = Set(
      try raw.select("SELECT name FROM sqlite_master WHERE type = 'table'", []) {
        $0.text(at: 0) ?? ""
      })
    XCTAssertFalse(tables.contains("global_role_assignments"))
    XCTAssertFalse(tables.contains("workspace_role_assignments"))
    XCTAssertTrue(
      tables.isSuperset(of: [
        "global_fallback_priority", "workspace_fallback_priorities",
        "global_role_fallback_priorities", "workspace_role_fallback_priorities",
        "last_manual_selection", "last_manual_cli_models", "reserved_quota_pools",
      ]))
    XCTAssertEqual(try raw.select("PRAGMA user_version", []) { $0.int(at: 0) }, [2])
  }

  /// 全体・役割の優先順は再オープンで復元し、グローバルの空リストは行削除、WS の空リストは空の上書きとして残す。
  func testFallbackPrioritiesRoundTripAndDistinguishEmptyOverrideFromInheritance() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("fallback-rt/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    try store.setGlobalFallbackPriority([Self.opus, Self.gpt], scope: .global)
    try store.setGlobalFallbackPriority([], scope: .workspace(Self.wsA))
    try store.setGlobalFallbackPriority([Self.gemini], scope: .workspace(Self.wsB))
    try store.setRoleFallbackPriority([Self.gpt], for: "reviewer", scope: .global)
    try store.setRoleFallbackPriority([], for: "reviewer", scope: .workspace(Self.wsA))
    try store.setRoleFallbackPriority([Self.gemini], for: "planner", scope: .workspace(Self.wsB))
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    let emptyOverride = reopened.resolveGlobalFallbackPriority(workspaceId: Self.wsA)
    XCTAssertEqual(emptyOverride.effective, [], "WS の空上書きはフォールバックなし")
    XCTAssertEqual(emptyOverride.source, .workspaceOverride(Self.wsA))
    XCTAssertEqual(emptyOverride.workspaceOverride, [])
    XCTAssertEqual(emptyOverride.globalChain, [Self.opus, Self.gpt])
    XCTAssertEqual(
      reopened.resolveGlobalFallbackPriority(workspaceId: Self.wsB).effective, [Self.gemini])
    let inherited = reopened.resolveGlobalFallbackPriority(workspaceId: UUID())
    XCTAssertEqual(inherited.effective, [Self.opus, Self.gpt])
    XCTAssertEqual(inherited.source, .global)
    XCTAssertNil(inherited.workspaceOverride)

    let roleEmpty = reopened.resolveRoleFallbackPriority(for: "reviewer", workspaceId: Self.wsA)
    XCTAssertEqual(roleEmpty.effectiveChain, [], "役割の WS 空上書きは WS の実効全体順（空）を使う")
    XCTAssertEqual(roleEmpty.workspaceRoleOverride, [])
    XCTAssertFalse(roleEmpty.isRoleSpecific)
    let roleGlobal = reopened.resolveRoleFallbackPriority(for: "reviewer", workspaceId: Self.wsB)
    XCTAssertEqual(roleGlobal.effectiveChain, [Self.gpt])
    XCTAssertEqual(roleGlobal.source, .global)
    let roleInherited = reopened.resolveRoleFallbackPriority(for: "planner", workspaceId: Self.wsA)
    XCTAssertEqual(roleInherited.source, .unset, "役割も WS の全体順も空なら未設定")
    XCTAssertEqual(
      reopened.resolveRoleFallbackPriority(for: "other", workspaceId: Self.wsB).source,
      .inheritedGlobalFallback)

    try reopened.setGlobalFallbackPriority([], scope: .global)
    XCTAssertEqual(reopened.resolveGlobalFallbackPriority(workspaceId: nil).source, .unset)
    XCTAssertTrue(
      try reopened.removeWorkspaceGlobalFallbackPriorityOverride(workspaceId: Self.wsA))
    XCTAssertNil(reopened.resolveGlobalFallbackPriority(workspaceId: Self.wsA).workspaceOverride)
    XCTAssertTrue(try reopened.removeRoleFallbackPriority(for: "reviewer", scope: .global))
    XCTAssertFalse(try reopened.removeRoleFallbackPriority(for: "reviewer", scope: .global))
    reopened.close()
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    XCTAssertEqual(
      try raw.select("SELECT COUNT(*) FROM global_fallback_priority", []) { $0.int(at: 0) }, [0],
      "グローバルの空リストは行を持たない")
  }

  /// workspace の削除は、その workspace の優先順（全体・役割）と指示だけを 1 トランザクションで消す。
  func testDeleteWorkspaceDataRemovesOnlyThatWorkspaceFallbackRows() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([Self.opus], scope: .global)
    try store.setGlobalFallbackPriority([Self.gpt], scope: .workspace(Self.wsA))
    try store.setRoleFallbackPriority([Self.gemini], for: "reviewer", scope: .workspace(Self.wsA))
    try store.setRoleFallbackPriority([], for: "planner", scope: .workspace(Self.wsA))
    try store.setInstruction("ws-a", scope: .workspace(Self.wsA))
    try store.setGlobalFallbackPriority([Self.gemini], scope: .workspace(Self.wsB))
    try store.setPoolReserved(true, kind: .claude, poolId: "plan")

    var notified: [HarnessConfigChangeKind] = []
    let observer = store.addChangeObserver { notified.append($0) }
    defer { store.removeChangeObserver(observer) }
    XCTAssertEqual(try store.deleteWorkspaceData(workspaceId: Self.wsA), 4)
    XCTAssertEqual(notified, [.fallbackPriorities])
    XCTAssertEqual(try store.deleteWorkspaceData(workspaceId: Self.wsA), 0)

    let fallback = store.snapshot().fallback
    XCTAssertNil(fallback.workspaceChains[Self.wsA])
    XCTAssertNil(fallback.workspaceRoleChains[Self.wsA], "空辞書を残さない")
    XCTAssertEqual(fallback.workspaceChains[Self.wsB], [Self.gemini], "他 workspace は残す")
    XCTAssertEqual(fallback.globalChain, [Self.opus])
    XCTAssertTrue(store.isPoolReserved(kind: .claude, poolId: "plan"), "温存は workspace に属さない")
  }

  /// 直近の手動選択は CLI（1 行）と CLI 別のモデル（CLI ごと 1 行）の 2 表で持ち、溝切替は CLI だけを更新して
  /// CLI 別のモデル記憶を保つ。CLI 既定を選び直すとその CLI のモデル記憶だけを消す。
  func testManualSelectionKeepsPerCLIModelsAcrossAgentSwitches() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("manual/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    try store.recordManualSelection(kind: .claude, model: "claude-opus-4-6")
    try store.recordManualSelection(kind: .codex, model: "gpt-5.4")
    try store.recordManualAgentSelection(kind: .claude)
    XCTAssertEqual(
      store.lastManualSelection(), HarnessManualSelection(kind: .claude, model: "claude-opus-4-6"))
    XCTAssertEqual(store.lastManualModel(for: .codex), "gpt-5.4", "溝切替は他 CLI の記憶を消さない")

    try store.recordManualSelection(kind: .codex, model: nil)
    XCTAssertEqual(store.lastManualSelection(), HarnessManualSelection(kind: .codex, model: nil))
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    XCTAssertEqual(reopened.lastManualSelection(), HarnessManualSelection(kind: .codex, model: nil))
    XCTAssertEqual(reopened.lastManualModel(for: .claude), "claude-opus-4-6")
    XCTAssertNil(reopened.lastManualModel(for: .codex), "CLI 既定の選択はそのモデル記憶を消す")
    reopened.close()
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    XCTAssertEqual(
      try raw.select("SELECT agent FROM last_manual_selection", []) { $0.text(at: 0) ?? "" },
      ["codex"])
    XCTAssertEqual(
      try raw.select("SELECT agent, model FROM last_manual_cli_models ORDER BY agent", []) {
        "\($0.text(at: 0) ?? ""):\($0.text(at: 1) ?? "")"
      }, ["claude:claude-opus-4-6"])
  }

  /// プールの温存は `(CLI, プール ID)` で冪等に付け外しでき、再オープンで復元して変更を 1 回ずつ通知する。
  func testReservedPoolsRoundTripIdempotentlyAndNotify() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("reserve/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    var notified: [HarnessConfigChangeKind] = []
    let observer = store.addChangeObserver { notified.append($0) }
    try store.setPoolReserved(true, kind: .claude, poolId: "seven_day_opus")
    try store.setPoolReserved(true, kind: .claude, poolId: "seven_day_opus")
    try store.setPoolReserved(true, kind: .codex, poolId: "codex")
    try store.setPoolReserved(false, kind: .codex, poolId: "codex")
    store.removeChangeObserver(observer)
    try store.setPoolReserved(true, kind: .agy, poolId: "Gemini Pro")
    XCTAssertEqual(notified, Array(repeating: .reservedPools, count: 4))
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(reopened.reservedPoolIds(for: .claude), ["seven_day_opus"])
    XCTAssertEqual(reopened.reservedPoolIds(for: .codex), [])
    XCTAssertTrue(reopened.isPoolReserved(kind: .agy, poolId: "Gemini Pro"))
  }

  /// 温存のキーは DB の `BINARY` 主キーと同じ生 UTF-8 で比べ、正準等価でもバイト列が異なるプール ID を別の枠として
  /// 共存させる（メモリと DB で件数が食い違って次回起動で DB ごと退避されない）。
  func testReservedPoolKeysCompareByRawUtf8() throws {
    let nfc = "\u{304C}"
    let nfd = "\u{304B}\u{3099}"
    XCTAssertNotEqual(
      HarnessQuotaPoolKey(kind: .agy, poolId: nfc), HarnessQuotaPoolKey(kind: .agy, poolId: nfd))
    XCTAssertEqual(
      Set([
        HarnessQuotaPoolKey(kind: .agy, poolId: nfc), HarnessQuotaPoolKey(kind: .agy, poolId: nfd),
      ]).count, 2)

    let folder = TestScratch.caseDir.appendingPathComponent(
      "reserve-nfc-nfd/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    try store.setPoolReserved(true, kind: .agy, poolId: nfc)
    try store.setPoolReserved(true, kind: .agy, poolId: nfd)
    XCTAssertEqual(store.reservedPools.count, 2)
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(for: folder), [], "正準等価な ID の共存で誤退避しない")
    XCTAssertTrue(reopened.isAvailable)
    XCTAssertEqual(reopened.reservedPools.count, 2)
  }

  /// 新しく作った v2 の DB を、v1 の構成（役割割り当て 2 表あり・新 7 表なし）へ戻して行を入れる。
  private func downgradeToV1(folder: URL) throws {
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
