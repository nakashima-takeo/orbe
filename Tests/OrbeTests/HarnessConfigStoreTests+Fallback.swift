import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConfigStoreTests {
  private static let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
  private static let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")
  private static let gemini = HarnessFallbackCandidate(kind: .agy, model: "gemini-3-pro")

  func testGlobalFallbackPriorityRoundTripsAndEmptyChainRemovesItsRow() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("fallback-rt/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    try store.setGlobalFallbackPriority([Self.opus, Self.gpt])
    try store.setGlobalFallbackPriority([Self.gemini, Self.opus])
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    XCTAssertEqual(
      reopened.snapshot().globalFallbackPriority, [Self.gemini, Self.opus], "最後に保存した並び順を保つ")
    try reopened.setGlobalFallbackPriority([])
    XCTAssertEqual(reopened.snapshot().globalFallbackPriority, [])
    reopened.close()
    let raw = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    XCTAssertEqual(
      try raw.select("SELECT COUNT(*) FROM global_fallback_priority", []) { $0.int(at: 0) }, [0],
      "空の優先順は行を持たない")
  }

  func testSavedFallbackNotesAreNormalizedAndSurviveReopening() throws {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "fallback-note/config", isDirectory: true)
    let store = HarnessConfigStore.open(folder: folder)
    let longest = String(repeating: "あ", count: 200)
    let notes: [(raw: String, stored: String?)] = [
      ("\u{3000} 設計・調査 \u{A0}", "設計・調査"),
      ("実装\u{3000}👩\u{200D}💻❤\u{FE0F}", "実装\u{3000}👩\u{200D}💻❤\u{FE0F}"),
      (longest, longest),
      (" \u{3000}", nil),
    ]
    func chain(_ note: (Int) -> String?) -> [HarnessFallbackCandidate] {
      notes.indices.map {
        HarnessFallbackCandidate(kind: .claude, model: "m\($0)", note: note($0))
      }
    }

    try store.setGlobalFallbackPriority(chain { notes[$0].raw })
    XCTAssertEqual(store.snapshot().globalFallbackPriority, chain { notes[$0].stored })
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(for: folder), [], "保存できたメモを理由に設定 DB を退避しない")
    XCTAssertEqual(reopened.snapshot().globalFallbackPriority, chain { notes[$0].stored })
  }

  func testDeleteWorkspaceDataKeepsAppWideFallbackSettings() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([Self.opus])
    try store.setPoolReserved(true, kind: .claude, poolId: "plan")
    try store.setInstruction("ws-a", scope: .workspace(Self.wsA))
    try store.setPluginEnabled(false, for: "tools", scope: .workspace(Self.wsA))
    try store.setPluginEnabled(false, for: "tools", scope: .workspace(Self.wsB))

    var notified: [HarnessConfigChangeKind] = []
    let observer = store.addChangeObserver { notified.append($0) }
    defer { store.removeChangeObserver(observer) }
    XCTAssertEqual(try store.deleteWorkspaceData(workspaceId: Self.wsA), 2)
    XCTAssertEqual(notified, [.pluginEnablement])
    XCTAssertEqual(try store.deleteWorkspaceData(workspaceId: Self.wsA), 0)

    XCTAssertEqual(store.disabledPlugins(workspaceId: Self.wsA), [])
    XCTAssertEqual(store.disabledPlugins(workspaceId: Self.wsB), ["tools"], "他 workspace は残す")
    XCTAssertEqual(store.snapshot().globalFallbackPriority, [Self.opus])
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
