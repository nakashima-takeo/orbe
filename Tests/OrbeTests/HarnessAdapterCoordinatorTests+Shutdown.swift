import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterCoordinator` と `HarnessRuntime` の 2 段終了プロトコル合流
/// （`fetchRegistry` 同一ターン窓・`install` の `operationTasks` 合流・解放前未完了確認・`finalizeForTermination`）、
/// `isKindInUse` 単一 SSOT 委譲、および `markTerminating()` 後の `uninstall` 結果書込抑止を守る。
extension HarnessAdapterCoordinatorTests {
  /// `HarnessRuntime` の `needsDeferredShutdown` / `beginShutdownAll()` / `finalizeForTermination()`
  /// が `adapterCoordinator` の進行中タスク（`fetchRegistry` 同一ターン窓・`install` の `operationTasks`）を
  /// 検知し、解放前の早抜けを防いで並列・同期キャンセル回収する。
  func testRuntimeShutdownMergesCoordinatorWork() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let (tar, sha) = makeBinaryTarGz()
    let regData = makeRegistryJSON(claudeVer: "1.0.0", claudeSHA: sha)
    let gate1 = AsyncGate()
    let gate2 = AsyncGate()

    // 1. fetchRegistry: 同一ターン窓で coordinator.hasPendingWork 単独寄与 + gate 解放前未完了確認。
    let rt1 = makeRuntime(adaptersDir: adaptersDir, fetchGate: gate1, regData: regData)
    defer { gate1.release() }
    rt1.adapterCoordinator.fetchRegistry()
    XCTAssertFalse(rt1.adapterManager.hasActiveTasks, "前提: 同一ターン直後は manager 未開始")
    XCTAssertTrue(rt1.adapterCoordinator.hasPendingWork)
    XCTAssertTrue(rt1.needsDeferredShutdown, "同一ターン窓でも coordinator.hasPendingWork 単独で遅延終了対象")
    pumpMain(until: { gate1.hasEntered }, "rt1 fetch 開始")

    var shutdown1Done = false
    let shutdownTask = rt1.beginShutdownAll()
    Task { @MainActor in
      await shutdownTask.value
      shutdown1Done = true
    }
    XCTAssertTrue(gate1.wasCancelled, "beginShutdownAll が同期でキャンセルを伝播")
    XCTAssertTrue(rt1.adapterCoordinator.isTerminating)
    nextTurn()
    XCTAssertFalse(shutdown1Done, "gate1 解放前に shutdownTask が早抜け完了しない")
    gate1.release()
    pumpMain(until: { shutdown1Done }, "rt1 シャットダウン完了")
    XCTAssertFalse(rt1.needsDeferredShutdown)
    XCTAssertFalse(rt1.adapterCoordinator.hasPendingWork)
    rt1.finalizeForTermination()

    // 2. install(kind:) の operationTasks 合流（同一ターン窓・解放前未完了・回収完了）。
    verifyRuntimeShutdownMergesOperationTask(adaptersDir: adaptersDir, regData: regData, tar: tar)

    // 3. finalizeForTermination でも同期キャンセルが伝播する。
    let rt2 = makeRuntime(adaptersDir: adaptersDir, fetchGate: gate2, regData: regData)
    defer {
      gate2.release()
      rt2.finalizeForTermination()
    }
    rt2.adapterCoordinator.fetchRegistry()
    pumpMain(until: { gate2.hasEntered }, "rt2 fetch 開始")
    rt2.finalizeForTermination()
    XCTAssertTrue(gate2.wasCancelled, "finalizeForTermination が同期でキャンセルを伝播")
    gate2.release()
    pumpMain(until: { !rt2.adapterCoordinator.hasPendingWork }, "rt2 回収完了")
  }

  /// `isKindInUse` が `manager.isKindInUse` と単一 SSOT で一致し、
  /// `markTerminating()` 後に完了・失敗した `uninstall` でも `noticeByKind` / `errorByKind` を書き込まない。
  func testIsKindInUseMatchesManagerSSOTAndTerminatingSuppressesUninstallResults() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let activeKinds = LockedBox<Set<HarnessAgentKind>>([])
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, pathProvider: { "/usr/bin:/bin" },
      isKindInUse: { kind in activeKinds.get().contains(kind) })
    let coord = HarnessAdapterCoordinator(manager: manager)

    // 1. isKindInUse は manager.isKindInUse の単一 SSOT へ委譲し動的に一致する。
    XCTAssertFalse(coord.isKindInUse(.claude))
    XCTAssertEqual(coord.isKindInUse(.claude), manager.isKindInUse(.claude))
    activeKinds.set([.claude])
    XCTAssertTrue(coord.isKindInUse(.claude))
    XCTAssertEqual(coord.isKindInUse(.claude), manager.isKindInUse(.claude))
    activeKinds.set([])
    XCTAssertFalse(coord.isKindInUse(.claude))

    // 2. markTerminating() 後に完了した uninstall 成功は noticeByKind を書き込まない。
    coord.uninstall(kind: .claude)
    XCTAssertTrue(coord.isOperationActive(for: .claude), "前提: 同一ターンで uninstall 実行中")
    coord.markTerminating()
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "終了ガード後の uninstall 完了")
    XCTAssertNil(coord.noticeByKind[.claude], "終了確定後の uninstall 完了で noticeByKind を書かない")
    XCTAssertNil(coord.errorByKind[.claude])

    // 3. markTerminating() 後に失敗した uninstall も errorByKind / noticeByKind を書き込まない。
    let failingManager = HarnessAdapterManager(
      adaptersFolder: { nil }, pathProvider: { "/usr/bin:/bin" }, isKindInUse: { _ in false })
    let failingCoord = HarnessAdapterCoordinator(manager: failingManager)
    failingCoord.uninstall(kind: .codex)
    XCTAssertTrue(failingCoord.isOperationActive(for: .codex))
    failingCoord.markTerminating()
    pumpMain(until: { !failingCoord.isOperationActive(for: .codex) }, "終了ガード後の uninstall 失敗")
    XCTAssertNil(failingCoord.errorByKind[.codex], "終了確定後の uninstall 失敗で errorByKind を書かない")
    XCTAssertNil(failingCoord.noticeByKind[.codex])

    // 対の検証: 終了ガード前なら同じ uninstall 失敗が errorByKind へ記録される。
    let normalFailCoord = HarnessAdapterCoordinator(manager: failingManager)
    normalFailCoord.uninstall(kind: .agy)
    pumpMain(until: { !normalFailCoord.isOperationActive(for: .agy) }, "通常 uninstall 失敗")
    XCTAssertEqual(normalFailCoord.errorByKind[.agy], .stateDirectoryUnavailable)
  }

  private func verifyRuntimeShutdownMergesOperationTask(
    adaptersDir: URL, regData: Data, tar: Data
  ) {
    let dlGate = AsyncGate()
    let rt = makeRuntime(
      adaptersDir: adaptersDir, fetchGate: nil, downloadGate: dlGate, regData: regData, tar: tar)
    defer {
      dlGate.release()
      rt.finalizeForTermination()
    }
    rt.adapterCoordinator.fetchRegistry()
    pumpMain(until: { rt.adapterCoordinator.registrySnapshot != nil }, "事前 registry 取得")

    rt.adapterCoordinator.install(kind: .claude)
    XCTAssertFalse(rt.adapterManager.hasActiveTasks, "前提: install 同一ターン直後は manager 未開始")
    XCTAssertTrue(rt.adapterCoordinator.hasPendingWork)
    XCTAssertTrue(rt.needsDeferredShutdown, "install 同一ターン窓でも遅延終了対象")
    pumpMain(until: { dlGate.hasEntered }, "install download 開始")

    var opShutdownDone = false
    let opShutdown = rt.beginShutdownAll()
    Task { @MainActor in
      await opShutdown.value
      opShutdownDone = true
    }
    XCTAssertTrue(dlGate.wasCancelled, "operationTasks へ同期キャンセル伝播")
    nextTurn()
    XCTAssertFalse(opShutdownDone, "dlGate 解放前に operationTasks 合流が早抜けしない")
    dlGate.release()
    pumpMain(until: { opShutdownDone }, "operationTasks 合流完了")
    XCTAssertFalse(rt.needsDeferredShutdown)
    XCTAssertFalse(rt.adapterCoordinator.hasPendingWork)
    XCTAssertFalse(rt.adapterCoordinator.isOperationActive(for: .claude))
  }

  private func makeRuntime(
    adaptersDir: URL,
    fetchGate: AsyncGate?,
    downloadGate: AsyncGate? = nil,
    regData: Data,
    tar: Data = Data()
  ) -> HarnessRuntime {
    let transport = StubHarnessAdapterHTTPTransport(
      fetch: { _, _ in
        if let fetchGate {
          _ = await fetchGate.wait(resumeOnCancel: false)
          try Task.checkCancellation()
        }
        return regData
      },
      download: { _, dest, _, _ in
        if let downloadGate {
          _ = await downloadGate.wait(resumeOnCancel: false)
          try Task.checkCancellation()
        }
        try tar.write(to: dest)
        return Int64(tar.count)
      })
    let convStore = HarnessConversationStore.open(pruneOnOpen: false)
    let cfgStore = HarnessConfigStore.open()
    let hubRegistry = HarnessHubRegistry(store: convStore, configStore: cfgStore)
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, transport: transport, pathProvider: { "/usr/bin:/bin" })
    return HarnessRuntime(
      conversationStore: convStore, configStore: cfgStore, hubRegistry: hubRegistry,
      adapterResolver: HarnessAdapterResolver(adaptersFolder: { adaptersDir }),
      adapterManager: manager)
  }
}
