import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterCoordinator` の初期化無通信・無 `StateDir` 作成、Registry 取得・キャンセル合流、
/// 導入/更新/削除の進捗・スロット排他・`onAvailabilityChange` 発火条件・`uninstall` 戻り値契約、
/// および `markTerminating()` と `HarnessRuntime` 2 段終了プロトコル合流を守る。
///
/// 壊れると何が起きるか: 導入の対象が無くても、起動したりパレットを開いたりするだけで外部通信や空ディレクトリ作成が走る、
/// キャンセル後片付け前に再実行が衝突する、失敗・削除・終了ガード後に誤って自動再接続が発火する、
/// 削除対象なしの `uninstall` で嘘の完了通知が出る、または進行中操作が終了待機から漏れて破損する。
@MainActor
final class HarnessAdapterCoordinatorTests: OrbeTestCase {
  typealias Support = HarnessAdapterTestSupport
  typealias TarGz = HarnessAdapterTarGzBuilder

  func makeRegistryJSON(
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

  func makeBinaryTarGz(_ body: String = "#!/bin/sh\nexit 0\n") -> (Data, String) {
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
    let coord = HarnessAdapterCoordinator(manager: manager)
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

  private static let unchanged = HarnessAdapterCoordinator.AvailabilityChange(
    kinds: [.claude], replacedInstallation: false)
  private static let replaced = HarnessAdapterCoordinator.AvailabilityChange(
    kinds: [.claude], replacedInstallation: true)

  /// 導入・更新の進捗観測（確定／不定）、節目通知分離、`onAvailabilityChange` の発火条件と導入物の変化の有無、
  /// 更新失敗時の非発火、操作キャンセル合流までのスロット排他、およびキャンセルで操作が 0 件になったときの
  /// `onOperationsBecameIdle` 発火を守る。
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
    let coord = HarnessAdapterCoordinator(manager: manager)
    defer { dlGate.release() }

    coord.fetchRegistry()
    pumpMain(until: { coord.registrySnapshot != nil }, "v1 registry 取得")

    var milestones = 0
    var idleFires = 0
    var changes: [HarnessAdapterCoordinator.AvailabilityChange] = []
    var nextRetryResult = true
    coord.onMilestoneChange = { milestones += 1 }
    coord.onOperationsBecameIdle = { idleFires += 1 }
    coord.onAvailabilityChange = { change in
      changes.append(change)
      return nextRetryResult ? change.kinds : []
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
    XCTAssertEqual(idleFires, 1, "キャンセルで操作が 0 件になったときも onOperationsBecameIdle を 1 回発火する")
    XCTAssertEqual(coord.noticeByKind[.claude], .cancelled)
    XCTAssertEqual(changes, [Self.unchanged, Self.unchanged], "導入の開始とキャンセルを、導入物の変化なしとして知らせる")

    coord.install(kind: .claude)
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "v1 導入完了")
    XCTAssertEqual(changes.suffix(2), [Self.unchanged, Self.replaced])
    XCTAssertEqual(
      coord.noticeByKind[.claude],
      .installed(HarnessSemVer(major: 1, minor: 0, patch: 0), autoRetried: true))

    // 2. 配布変更失敗では非発火、正常 v2 binary 更新で発火（autoRetried: false）。
    nextRetryResult = false
    changes.removeAll()
    verifyUpdateDistributionSwitchAndSuccess(
      coord: coord, regData: regData, v2SHA: v2SHA, changes: { changes })
  }

  private func verifyUpdateDistributionSwitchAndSuccess(
    coord: HarnessAdapterCoordinator,
    regData: LockedBox<Data>,
    v2SHA: String,
    changes: () -> [HarnessAdapterCoordinator.AvailabilityChange]
  ) {
    regData.set(makeRegistryJSON(claudeVer: "2.0.0", claudeSHA: v2SHA, claudeAsNPX: true))
    coord.fetchRegistry()
    pumpMain(
      until: { coord.registrySnapshot?.entry(for: .claude)?.version.major == 2 }, "npx registry")
    coord.update(kind: .claude)
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "配布変更失敗完了")
    XCTAssertEqual(coord.errorByKind[.claude], .unsupportedDistributionSwitch(.claude))
    XCTAssertEqual(changes(), [], "更新の失敗では onAvailabilityChange 非発火")

    regData.set(makeRegistryJSON(claudeVer: "2.0.0", claudeSHA: v2SHA, claudeAsNPX: false))
    coord.fetchRegistry()
    pumpMain(
      until: {
        if case .binary = coord.registrySnapshot?.entry(for: .claude)?.distribution { return true }
        return false
      }, "v2 binary registry")
    coord.update(kind: .claude)
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "v2 更新完了")
    XCTAssertEqual(changes(), [Self.replaced])
    XCTAssertEqual(
      coord.noticeByKind[.claude],
      .updated(HarnessSemVer(major: 2, minor: 0, patch: 0), autoRetried: false))
  }

  /// `uninstall` は対象なし（`false`）で完了通知・自動再接続評価を抑止し、削除成功（`true`）では
  /// `onAvailabilityChange` を評価して `.uninstalled(autoRetried:)` を立てる。
  func testUninstallNoticeContractAndAutoRetryHook() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, pathProvider: { "/usr/bin:/bin" })
    let coord = HarnessAdapterCoordinator(manager: manager)

    var hookedKinds: [HarnessAgentKind] = []
    coord.onAvailabilityChange = { change in
      hookedKinds.append(contentsOf: change.kinds)
      return change.kinds
    }

    coord.uninstall(kind: .agy)
    pumpMain(until: { !coord.isOperationActive(for: .agy) }, "未導入 uninstall 完了")
    XCTAssertNil(coord.noticeByKind[.agy], "戻り値 false では完了通知を出さない")
    XCTAssertNil(coord.errorByKind[.agy])
    XCTAssertTrue(hookedKinds.isEmpty, "未導入 uninstall では onAvailabilityChange 非発火")

    coord.uninstall(kind: .claude)
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "導入済み uninstall 完了")
    XCTAssertEqual(coord.noticeByKind[.claude], .uninstalled(autoRetried: true))
    XCTAssertEqual(hookedKinds, [.claude], "削除成功時は onAvailabilityChange を評価する")
  }

  /// `markTerminating()` 後の新規操作・`onAvailabilityChange` 遮断を守る。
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
    let coord = HarnessAdapterCoordinator(manager: manager)
    defer { dlGate.release() }

    var changeCount = 0
    coord.onAvailabilityChange = { change in
      changeCount += 1
      return change.kinds
    }
    coord.fetchRegistry()
    pumpMain(until: { coord.registrySnapshot != nil }, "事前 registry 取得")
    coord.install(kind: .claude)
    pumpMain(until: { dlGate.hasEntered }, "install 開始")
    XCTAssertEqual(changeCount, 1, "開始の通知")

    coord.markTerminating()
    dlGate.release()
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "install 完了")
    XCTAssertEqual(changeCount, 1, "終了ガード後の完了では onAvailabilityChange 非発火")
    XCTAssertNil(coord.noticeByKind[.claude])

    let callsBefore = fetchCount.get()
    coord.fetchRegistry()
    coord.install(kind: .claude)
    coord.uninstall(kind: .claude)
    XCTAssertFalse(coord.hasPendingWork)
    XCTAssertEqual(fetchCount.get(), callsBefore)
  }
}

extension HarnessAdapterCoordinatorTests {
  private func makeDualBinaryRegistryJSON(claudeSHA: String, codexSHA: String) -> Data {
    let json = """
      {
        "version": "1",
        "agents": [
          {
            "id": "claude-acp", "name": "Claude ACP", "version": "1.0.0",
            "distribution": {
              "binary": {
                "darwin-aarch64": {
                  "archive": "https://cdn.example.com/claude-1.0.0.tar.gz",
                  "sha256": "\(claudeSHA)", "cmd": "bin/claude-acp"
                }
              }
            }
          },
          {
            "id": "codex-acp", "name": "Codex ACP", "version": "1.0.0",
            "distribution": {
              "binary": {
                "darwin-aarch64": {
                  "archive": "https://cdn.example.com/codex-1.0.0.tar.gz",
                  "sha256": "\(codexSHA)", "cmd": "bin/codex-acp"
                }
              }
            }
          }
        ]
      }
      """
    return Data(json.utf8)
  }

  /// 異種別 2 操作が並行進行中は 1 本目終了時に `onOperationsBecameIdle` を発火せず、
  /// 全操作が完了して 0 件になった時点でちょうど 1 回発火することを守る。
  func testOnOperationsBecameIdleFiresOnceWhenAllConcurrentOperationsFinish() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let (claudeTar, claudeSHA) = makeBinaryTarGz("#!/bin/sh\necho claude\n")
    let codexTar = TarGz.buildTarGz([
      TarGz.file("bin/codex-acp", content: Data("#!/bin/sh\necho codex\n".utf8), mode: 0o755)
    ])
    let regData = makeDualBinaryRegistryJSON(
      claudeSHA: claudeSHA, codexSHA: Support.sha256Hex(codexTar))
    let claudeGate = AsyncGate()
    let codexGate = AsyncGate()
    let transport = StubHarnessAdapterHTTPTransport(
      fetch: { _, _ in regData },
      download: { url, dest, _, _ in
        if url.absoluteString.contains("claude") {
          _ = await claudeGate.wait(resumeOnCancel: false)
          try claudeTar.write(to: dest)
          return Int64(claudeTar.count)
        }
        _ = await codexGate.wait(resumeOnCancel: false)
        try codexTar.write(to: dest)
        return Int64(codexTar.count)
      })
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, transport: transport, pathProvider: { "/usr/bin:/bin" })
    let coord = HarnessAdapterCoordinator(manager: manager)
    defer {
      claudeGate.release()
      codexGate.release()
    }

    var idleFires = 0
    coord.onOperationsBecameIdle = { idleFires += 1 }
    coord.fetchRegistry()
    pumpMain(until: { coord.registrySnapshot != nil }, "2 種別 registry 取得")

    coord.install(kind: .claude)
    coord.install(kind: .codex)
    pumpMain(until: { claudeGate.hasEntered && codexGate.hasEntered }, "両種別が並行ダウンロード中")
    XCTAssertEqual(idleFires, 0)

    claudeGate.release()
    pumpMain(until: { !coord.isOperationActive(for: .claude) }, "claude のみ先に完了")
    XCTAssertTrue(coord.hasActiveOperations, "codex が残存しているため稼働中")
    XCTAssertEqual(idleFires, 0, "並行操作が残存している間は onOperationsBecameIdle を発火しない")

    codexGate.release()
    pumpMain(until: { !coord.hasActiveOperations }, "全操作完了")
    XCTAssertEqual(idleFires, 1, "全操作が 0 件になった時点でちょうど 1 回発火する")
  }
}
