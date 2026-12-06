import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAdapterManagerTests {
  /// 同一 `kind` の並行操作は `.operationInProgress` で拒否し、異種別は並行実行できる。
  /// キャンセルは内部後片付け・`.staging` 削除・slot 解放の完了後に `.cancelled` を返し、直後の再試行が成功する。
  /// `cancelAllAndWait()` は実行中 `fetchRegistry()` も停止・待機する。
  func testPerKindExclusivityCrossKindConcurrencyAndStructuredCancellation() throws {
    let zipData = Zip.build([
      .file("bin/adapter", content: Data("#!/bin/sh\nexit 0\n".utf8), mode: 0o755)
    ])
    let sha = Support.sha256Hex(zipData)
    let claudeGate = AsyncGate()
    let fetchGate = AsyncGate()
    let blockClaude = LockedBox(true)

    let transport = StubHarnessAdapterHTTPTransport(
      fetch: { _, _ in
        _ = await fetchGate.wait(resumeOnCancel: true)
        throw CancellationError()
      },
      download: { url, dest, _, _ in
        if url.lastPathComponent == "claude.zip", blockClaude.get() {
          _ = await claudeGate.wait(resumeOnCancel: false)
          throw CancellationError()
        }
        try zipData.write(to: dest)
        return Int64(zipData.count)
      })
    let manager = HarnessAdapterManager(transport: transport)
    let claudeEntry = Support.makeBinaryEntry(
      kind: .claude, archiveURL: "https://example.com/claude.zip", sha256: sha)
    let codexEntry = Support.makeBinaryEntry(
      kind: .codex, archiveURL: "https://example.com/codex.zip", sha256: sha)

    var firstOutcome: Result<HarnessManagedAdapterManifest, Error>?
    let firstTask = Task { @MainActor in
      do { firstOutcome = .success(try await manager.install(claudeEntry)) } catch {
        firstOutcome = .failure(error)
      }
    }
    pumpMain(until: { claudeGate.hasEntered }, "claude ダウンロードが開始している")
    XCTAssertTrue(manager.isOperationInProgress(for: .claude))

    // 同一 kind は拒否、異種別 codex は並行完了
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.install(claudeEntry) }
    ) { XCTAssertEqual($0 as? HarnessAdapterError, .operationInProgress(.claude)) }

    let codexManifest = try HarnessEngineTestSupport.awaitMain {
      try await manager.install(codexEntry)
    }
    XCTAssertEqual(codexManifest.kind, .codex)

    // 呼び出し側 Task をキャンセルしても、内部後片付け（gate release）完了まで復帰しない
    firstTask.cancel()
    pumpMain(until: { claudeGate.wasCancelled }, "内部 worker へキャンセルが伝播した")
    XCTAssertNil(firstOutcome, "後片付け完了前に復帰してはならない")
    claudeGate.release()
    pumpMain(until: { firstOutcome != nil }, "後片付け後に復帰した")
    if case .failure(let error) = firstOutcome {
      XCTAssertEqual(error as? HarnessAdapterError, .cancelled)
    } else {
      XCTFail("expected cancelled")
    }
    XCTAssertFalse(manager.isOperationInProgress(for: .claude))
    XCTAssertEqual(try stagingEntries(in: try harnessAdaptersFolder()), [])

    // 直後の同一 kind 再試行が operationInProgress にならず成功
    blockClaude.set(false)
    let retried = try HarnessEngineTestSupport.awaitMain { try await manager.install(claudeEntry) }
    XCTAssertEqual(retried.kind, .claude)

    assertCancelAllStopsFetchRegistry(manager: manager, fetchGate: fetchGate)
  }

  private func assertCancelAllStopsFetchRegistry(
    manager: HarnessAdapterManager, fetchGate: AsyncGate
  ) {
    var fetchOutcome: Result<HarnessRegistrySnapshot, Error>?
    Task { @MainActor in
      do { fetchOutcome = .success(try await manager.fetchRegistry()) } catch {
        fetchOutcome = .failure(error)
      }
    }
    pumpMain(until: { fetchGate.hasEntered }, "fetchRegistry が開始している")
    HarnessEngineTestSupport.awaitMainVoid { await manager.cancelAllAndWait() }
    pumpMain(until: { fetchOutcome != nil }, "cancelAllAndWait 後に fetchRegistry が終了する")
    if case .failure(let error) = fetchOutcome {
      XCTAssertEqual(error as? HarnessAdapterError, .cancelled)
    } else {
      XCTFail("expected cancelled for fetchRegistry")
    }
  }

  /// 進捗通知は逆行チャンクを破棄して単調に進み、`onStateChange` を途中で差し替えても
  /// `latestProgress(for:)` と後続通知で進行中状態を引き継げる。
  func testMonotonicProgressAndResubscribableStateChange() throws {
    let body = "#!/bin/sh\n# " + String(repeating: "x", count: 200) + "\nexit 0\n"
    let zipData = Zip.build([.file("bin/adapter", content: Data(body.utf8), mode: 0o755)])
    let midGate = AsyncGate()
    let transport = StubHarnessAdapterHTTPTransport(download: { _, dest, _, onProgress in
      onProgress(.init(bytesReceived: 50, totalBytes: 100))
      _ = await midGate.wait(resumeOnCancel: true)
      // current == 0 は ProgressThrottle を通過するため @MainActor の単調性ガードへ直接到達する。
      onProgress(.init(bytesReceived: 0, totalBytes: 100))
      await MainActor.run {}
      try zipData.write(to: dest)
      onProgress(.init(bytesReceived: Int64(zipData.count), totalBytes: Int64(zipData.count)))
      return Int64(zipData.count)
    })
    let manager = HarnessAdapterManager(transport: transport)
    var firstSubscriberCalls = 0
    var secondSubscriberCalls = 0
    var phases: [HarnessAdapterProgress.Phase] = []
    manager.onStateChange = { _ in firstSubscriberCalls += 1 }

    let entry = Support.makeBinaryEntry(kind: .claude, sha256: Support.sha256Hex(zipData))
    var done = false
    Task { @MainActor in
      _ = try? await manager.install(entry) { phases.append($0.phase) }
      done = true
    }
    pumpMain(
      until: {
        midGate.hasEntered
          && manager.latestProgress(for: .claude)?.phase
            == .downloading(bytesReceived: 50, totalBytes: 100)
      }, "50/100 の進捗が latestProgress に反映された")
    XCTAssertGreaterThan(firstSubscriberCalls, 0)

    // 購読者差し替え（SettingsPaletteModel 再生成相当）
    manager.onStateChange = { _ in secondSubscriberCalls += 1 }
    XCTAssertEqual(
      manager.latestProgress(for: .claude)?.phase,
      .downloading(bytesReceived: 50, totalBytes: 100))
    midGate.release()
    pumpMain(until: { done }, "導入が完了した")

    XCTAssertGreaterThan(secondSubscriberCalls, 0, "差し替え後の購読者へ完了まで通知される")
    XCTAssertNil(manager.latestProgress(for: .claude), "完了後は latestProgress がクリアされる")
    XCTAssertFalse(
      phases.contains(.downloading(bytesReceived: 0, totalBytes: 100)),
      "逆行進捗は破棄される")
    for pair in zip(phases, phases.dropFirst()) {
      XCTAssertTrue(pair.1.isMonotonicAfter(pair.0), "非単調遷移: \(pair.0) -> \(pair.1)")
    }
    XCTAssertTrue(phases.contains(.verifying))
    XCTAssertTrue(phases.contains(.activating))
  }

  /// 既定引数での `HarnessRegistryClient()` / `HarnessAdapterManager()` 生成は通信もディレクトリ作成も行わず、
  /// 明示操作時は `TestIsolation` の遮断 seam により `.networkBlockedInTest` で失敗する。
  func testDefaultFactoriesDoNotTouchNetworkOrCreateFolderOnInit() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let client = HarnessRegistryClient()
    let manager = HarnessAdapterManager()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: adaptersDir.path),
      "初期化だけでは harness/adapters/ を作らない")

    XCTAssertThrowsError(try HarnessTestSupport.awaitResult { try await client.fetch() }) {
      XCTAssertEqual($0 as? HarnessAdapterError, .networkBlockedInTest)
    }
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.fetchRegistry() }
    ) {
      XCTAssertEqual($0 as? HarnessAdapterError, .networkBlockedInTest)
    }

    let binEntry = Support.makeBinaryEntry(sha256: String(repeating: "a", count: 64))
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.install(binEntry) }
    ) { XCTAssertEqual($0 as? HarnessAdapterError, .networkBlockedInTest) }

    let toolDir = try Support.makeToolchainDir(named: "blocked-tool")
    let npxManager = HarnessAdapterManager(pathProvider: { toolDir.path })
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain {
        try await npxManager.install(Support.makeNPXEntry())
      }
    ) { XCTAssertEqual($0 as? HarnessAdapterError, .networkBlockedInTest) }
  }
}
