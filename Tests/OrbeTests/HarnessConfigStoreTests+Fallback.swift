import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConfigStoreTests {
  private static let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
  private static let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")
  private static let gemini = HarnessFallbackCandidate(kind: .agy, model: "gemini-3-pro")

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

  func testQualifiedRoleFallbackPrioritiesSurviveReopenAsRoleSpecific() throws {
    let segment = String(repeating: "a", count: HarnessIdentifier.maxSegmentBytes)
    let longest = "\(segment):\(segment)"
    let folder = TestScratch.caseDir.appendingPathComponent(
      "qualified-role/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    try store.setGlobalFallbackPriority([Self.opus], scope: .global)
    try store.setRoleFallbackPriority([Self.gpt], for: longest, scope: .global)
    try store.setRoleFallbackPriority(
      [Self.gemini], for: "kit:reviewer", scope: .workspace(Self.wsA))
    for invalid in ["\(longest)a", "kit:", "a:b:c"] {
      assertStoreError(
        try store.setRoleFallbackPriority([Self.gpt], for: invalid, scope: .global),
        .invalidRoleName(invalid))
    }
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(for: folder), [], "修飾の役割名で誤退避しない")
    let global = reopened.resolveRoleFallbackPriority(for: longest, workspaceId: nil)
    XCTAssertEqual(global.effectiveChain, [Self.gpt], "全体の優先順へフォールバックしない")
    XCTAssertTrue(global.isRoleSpecific)
    let workspace = reopened.resolveRoleFallbackPriority(for: "kit:reviewer", workspaceId: Self.wsA)
    XCTAssertEqual(workspace.effectiveChain, [Self.gemini])
    XCTAssertTrue(workspace.isRoleSpecific)
    XCTAssertEqual(
      reopened.resolveRoleFallbackPriority(for: "kit:reviewer", workspaceId: Self.wsB)
        .effectiveChain, [Self.opus], "未設定の workspace では全体の優先順を継承する")
  }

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

  func testManualSelectionKeepsPerCLIModelsAcrossAgentSwitches() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("manual/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    try store.recordManualSelection(kind: .claude, model: "claude-opus-4-6")
    try store.recordManualSelection(kind: .codex, model: "gpt-5.4")
    XCTAssertEqual(
      store.lastManualSelection(), HarnessManualSelection(kind: .codex, model: "gpt-5.4"))
    XCTAssertEqual(
      store.lastManualModel(for: .claude), "claude-opus-4-6", "別 CLI の選択は他 CLI の記憶を消さない")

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
}
