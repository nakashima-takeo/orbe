import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterCoordinator` の初期化無通信・無 `StateDir` 作成、Registry 取得・キャンセル合流、
/// 導入/更新/削除の進捗・スロット排他・`onAdapterAvailable` 発火条件・`uninstall` 戻り値契約、
/// および `markTerminating()` と `HarnessRuntime` 2 段終了プロトコル合流を守る。
///
/// 壊れると何が起きるか: 起動やパレット開封だけで外部通信や空ディレクトリ作成が走る、
/// キャンセル後片付け前に再実行が衝突する、失敗・削除・終了ガード後に誤って自動再接続が発火する、
/// 削除対象なしの `uninstall` で嘘の完了通知が出る、または進行中操作が終了待機から漏れて破損する。
@MainActor
final class HarnessAdapterCoordinatorTests: OrbeTestCase {
  private typealias Support = HarnessAdapterTestSupport
  private typealias TarGz = HarnessAdapterTarGzBuilder

  private func makeRegistryJSON(
    claudeVer: String,
    claudeSHA: String,
    claudeAsNPX: Bool = false
  ) -> Data {
    let claudeDist: String =
      claudeAsNPX
      ? #""npx": { "package": "@anthropic/claude-acp@\#(claudeVer)" }"#
      : """
      "binary": {
        "darwin-aarch64": {
          "archive": "https://cdn.example.com/claude-\(claudeVer).tar.gz",
          "sha256": "\(claudeSHA)",
          "cmd": "bin/claude-acp"
        }
      }
      """
    let json = """
      {
        "version": "1",
        "agents": [
          {
            "id": "claude-acp",
            "name": "Claude ACP",
            "version": "\(claudeVer)",
            "distribution": { \(claudeDist) }
          }
        ]
      }
      """
    return Data(json.utf8)
  }

  private func makeBinaryTarGz(_ body: String = "#!/bin/sh\nexit 0\n") -> (Data, String) {
    let entries = [
      TarGz.file("bin/claude-acp", content: Data(body.utf8), mode: 0o755),
      TarGz.file("share/readme.txt", content: Data("ok".utf8), mode: 0o644),
    ]
    let archive = TarGz.buildTarGz(entries)
    return (archive, Support.sha256Hex(archive))
  }

  /// `init` が外部通信・`adapters/` 作成を行わず、明示 `fetchRegistry()` の重複抑止・
  /// キャンセル合流完了までのスロット保持・失敗記録・再取得成功が守られる。
  func testInitSilentAndRegistryFetchCancelFlow() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let gate = AsyncGate()
    let fetchCalls = LockedBox(0)
    let mode = LockedBox("gate")
    let (_, sha) = makeBinaryTarGz()
    let okData = makeRegistryJSON(claudeVer: "1.0.0", claudeSHA: sha)
    let transport = StubHarnessAdapterHTTPTransport(fetch: { _, _ in
      fetchCalls.mutate { $0 += 1 }
      switch mode.get() {
      case "gate":
        _ = await gate.wait(resumeOnCancel: false)
        try Task.checkCancellation()
        return okData
      case "fail":
        throw HarnessAdapterError.httpError(statusCode: 503)
      default:
        return okData
      }
    })
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, transport: transport, pathProvider: { "/usr/bin:/bin" })
    let coord = HarnessAdapterCoordinator(manager: manager, isKindInUse: { _ in false })
    defer { gate.release() }

    XCTAssertEqual(fetchCalls.get(), 0, "init で外部通信しない")
    XCTAssertFalse(FileManager.default.fileExists(atPath: adaptersDir.path))

    coord.fetchRegistry()
    pumpMain(until: { gate.hasEntered }, "fetch 到達")
    coord.fetchRegistry()
    XCTAssertEqual(fetchCalls.get(), 1, "進行中の重複 fetch を遮断")
    XCTAssertTrue(coord.hasPendingWork)

    coord.cancelRegistryFetch()
    XCTAssertTrue(coord.isCancellingRegistryFetch)
    coord.fetchRegistry()
    nextTurn()
    XCTAssertTrue(coord.isCancellingRegistryFetch, "キャンセル合流完了前は再 fetch を遮断")
    XCTAssertEqual(fetchCalls.get(), 1, "キャンセル合流完了前の再 fetch を遮断")

    gate.release()
    pumpMain(until: { !coord.isFetchingRegistry && !coord.hasPendingWork }, "キャンセル合流")
    XCTAssertNil(coord.registryError, "キャンセルはエラー扱いしない")

    mode.set("fail")
    coord.fetchRegistry()
    pumpMain(until: { !coord.isFetchingRegistry }, "失敗完了")
    XCTAssertEqual(coord.registryError, .httpError(statusCode: 503))

    mode.set("ok")
    coord.fetchRegistry()
    pumpMain(until: { !coord.isFetchingRegistry }, "成功完了")
    XCTAssertNil(coord.registryError)
    XCTAssertEqual(coord.registrySnapshot?.entry(for: .claude)?.version.description, "1.0.0")
  }

  /// 導入・更新の進捗観測（確定／不定）、節目通知分離、`onAdapterAvailable` 発火条件、
  /// 失敗時の非発火、および操作キャンセル合流までのスロット排他を守る。
  func testInstallUpdateProgressCancelAndHooks() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let (v1Tar, v1SHA) = makeBinaryTarGz("#!/bin/sh\necho v1\n")
    let (v2Tar, v2SHA) = makeBinaryTarGz("#!/bin/sh\necho v2\n")
    let regData = LockedBox(makeRegistryJSON(claudeVer: "1.0.0", claudeSHA: v1SHA))
    let dlGate = AsyncGate()
    let dlCount = LockedBox(0)
    let transport = StubHarnessAdapterHTTPTransport(
      fetch: { _, _ in regData.get() },
      download: { url, dest, _, onProgress in
        dlCount.mutate { $0 += 1 }
        let data = url.absoluteString.contains("2.0.0") ? v2Tar : v1Tar
        onProgress(.init(bytesReceived: 10, totalBytes: Int64(data.count)))
        if dlCount.get() == 1 {
          _ = await dlGate.wait(resumeOnCancel: false)
          try Task.checkCancellation()
        }
        try data.write(to: dest)
        onProgress(.init(bytesReceived: Int64(data.count), totalBytes: Int64(data.count)))
        return Int64(data.count)
      })
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, transport: transport, pathProvider: { "/usr/bin:/bin" })
    let coord = HarnessAdapterCoordinator(manager: manager, isKindInUse: { _ in false })
    defer { dlGate.release() }

    coord.fetchRegistry()
    pumpMain(until: { coord.registrySnapshot != nil }, "v1 registry 取得")

    var milestones = 0
    var available: [HarnessAgentKind] = []
    var nextRetryResult = true
    coord.onMilestoneChange = { milestones += 1 }
    coord.onAdapterAvailable = { kind in
      available.append(kind)
      return nextRetryResult
    }

    // 1. 導入開始 → 進捗観測 → キャンセル要求中スロット保持 → 合流後 .cancelled → 再導入成功。
    coord.install(kind: .claude)
    pumpMain(until: { dlGate.hasEntered && coord.progressByKind[.claude] != nil }, "進捗到達")
    XCTAssertEqual(milestones, 1, "進捗チャンクでは onMilestoneChange を発火しない")
    coord.cancel(kind: .claude)
    coord.install(kind: .claude)
    nextTurn()
    XCTAssertTrue(coord.cancellingKinds.contains(.claude), "キャンセル合流前は再実行を遮断")
    XCTAssertEqual(dlCount.get(), 1, "キャンセル合流前は再実行を遮断")

    dlGate.release()
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "キャンセル合流完了")
    XCTAssertEqual(coord.noticeByKind[.claude], .cancelled)
    XCTAssertTrue(available.isEmpty, "キャンセル時は onAdapterAvailable 非発火")

    coord.install(kind: .claude)
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "v1 導入完了")
    XCTAssertEqual(available, [.claude])
    XCTAssertEqual(
      coord.noticeByKind[.claude],
      .installed(HarnessSemVer(major: 1, minor: 0, patch: 0), autoRetried: true))

    // 2. 配布変更失敗では非発火、正常 v2 binary 更新で発火（autoRetried: false）。
    nextRetryResult = false
    verifyUpdateDistributionSwitchAndSuccess(
      coord: coord, regData: regData, v2SHA: v2SHA, available: { available })
  }

  private func verifyUpdateDistributionSwitchAndSuccess(
    coord: HarnessAdapterCoordinator,
    regData: LockedBox<Data>,
    v2SHA: String,
    available: () -> [HarnessAgentKind]
  ) {
    regData.set(makeRegistryJSON(claudeVer: "2.0.0", claudeSHA: v2SHA, claudeAsNPX: true))
    coord.fetchRegistry()
    pumpMain(
      until: { coord.registrySnapshot?.entry(for: .claude)?.version.major == 2 }, "npx registry")
    coord.update(kind: .claude)
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "配布変更失敗完了")
    XCTAssertEqual(coord.errorByKind[.claude], .unsupportedDistributionSwitch(.claude))
    XCTAssertEqual(available(), [.claude], "失敗時は onAdapterAvailable 非発火")

    regData.set(makeRegistryJSON(claudeVer: "2.0.0", claudeSHA: v2SHA, claudeAsNPX: false))
    coord.fetchRegistry()
    pumpMain(
      until: {
        if case .binary = coord.registrySnapshot?.entry(for: .claude)?.distribution { return true }
        return false
      }, "v2 binary registry")
    coord.update(kind: .claude)
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "v2 更新完了")
    XCTAssertEqual(available(), [.claude, .claude])
    XCTAssertEqual(
      coord.noticeByKind[.claude],
      .updated(HarnessSemVer(major: 2, minor: 0, patch: 0), autoRetried: false))
  }

  /// `uninstall` は対象なし（`false`）で完了通知を抑止し、削除成功（`true`）では
  /// `.uninstalled` のみ立てて `onAdapterAvailable` を発火しない。
  func testUninstallNoticeContractAndNoHook() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, pathProvider: { "/usr/bin:/bin" })
    let coord = HarnessAdapterCoordinator(manager: manager, isKindInUse: { _ in false })

    var hookCount = 0
    coord.onAdapterAvailable = { _ in
      hookCount += 1
      return true
    }

    coord.uninstall(kind: .agy)
    pumpMain(until: { !coord.isOperationActive(for: .agy) }, "未導入 uninstall 完了")
    XCTAssertNil(coord.noticeByKind[.agy], "戻り値 false では完了通知を出さない")
    XCTAssertNil(coord.errorByKind[.agy])
    XCTAssertEqual(hookCount, 0)

    coord.uninstall(kind: .claude)
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "導入済み uninstall 完了")
    XCTAssertEqual(coord.noticeByKind[.claude], .uninstalled)
    XCTAssertEqual(hookCount, 0, "uninstall では onAdapterAvailable 非発火")
  }

  /// `markTerminating()` 後の新規操作・`onAdapterAvailable` 遮断を守る。
  func testMarkTerminatingBlocksNewOpsAndHook() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let (tar, sha) = makeBinaryTarGz()
    let regData = makeRegistryJSON(claudeVer: "1.0.0", claudeSHA: sha)
    let dlGate = AsyncGate()
    let fetchCount = LockedBox(0)
    let transport = StubHarnessAdapterHTTPTransport(
      fetch: { _, _ in
        fetchCount.mutate { $0 += 1 }
        return regData
      },
      download: { _, dest, _, _ in
        _ = await dlGate.wait(resumeOnCancel: false)
        try tar.write(to: dest)
        return Int64(tar.count)
      })
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, transport: transport, pathProvider: { "/usr/bin:/bin" })
    let coord = HarnessAdapterCoordinator(manager: manager, isKindInUse: { _ in false })
    defer { dlGate.release() }

    var availableFired = 0
    coord.onAdapterAvailable = { _ in
      availableFired += 1
      return true
    }
    coord.fetchRegistry()
    pumpMain(until: { coord.registrySnapshot != nil }, "事前 registry 取得")
    coord.install(kind: .claude)
    pumpMain(until: { dlGate.hasEntered }, "install 開始")

    coord.markTerminating()
    dlGate.release()
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "install 完了")
    XCTAssertEqual(availableFired, 0, "終了ガード後の完了では onAdapterAvailable 非発火")
    XCTAssertNil(coord.noticeByKind[.claude])

    let callsBefore = fetchCount.get()
    coord.fetchRegistry()
    coord.install(kind: .claude)
    coord.uninstall(kind: .claude)
    XCTAssertFalse(coord.hasPendingWork)
    XCTAssertEqual(fetchCount.get(), callsBefore)
  }

  /// `HarnessRuntime` の `needsDeferredShutdown` / `beginShutdownAll()` / `finalizeForTermination()`
  /// が `adapterCoordinator` の進行中タスクを正しく検知し並列・同期キャンセル回収する。
  func testRuntimeShutdownMergesCoordinatorWork() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let (_, sha) = makeBinaryTarGz()
    let regData = makeRegistryJSON(claudeVer: "1.0.0", claudeSHA: sha)
    let gate1 = AsyncGate()
    let gate2 = AsyncGate()

    let rt1 = makeRuntime(adaptersDir: adaptersDir, gate: gate1, regData: regData)
    defer { gate1.release() }
    rt1.adapterCoordinator.fetchRegistry()
    pumpMain(until: { gate1.hasEntered }, "rt1 fetch 開始")
    XCTAssertTrue(rt1.needsDeferredShutdown, "coordinator 作業中は遅延終了対象")

    let shutdownTask = rt1.beginShutdownAll()
    XCTAssertTrue(gate1.wasCancelled, "beginShutdownAll が同期でキャンセルを伝播")
    XCTAssertTrue(rt1.adapterCoordinator.isTerminating)
    gate1.release()
    HarnessEngineTestSupport.awaitMainVoid { await shutdownTask.value }
    XCTAssertFalse(rt1.needsDeferredShutdown)
    XCTAssertFalse(rt1.adapterCoordinator.hasPendingWork)
    rt1.finalizeForTermination()

    // finalizeForTermination でも同期キャンセルが伝播する。
    let rt2 = makeRuntime(adaptersDir: adaptersDir, gate: gate2, regData: regData)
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

  private func makeRuntime(
    adaptersDir: URL, gate: AsyncGate, regData: Data
  ) -> HarnessRuntime {
    let transport = StubHarnessAdapterHTTPTransport(fetch: { _, _ in
      _ = await gate.wait(resumeOnCancel: false)
      try Task.checkCancellation()
      return regData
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
