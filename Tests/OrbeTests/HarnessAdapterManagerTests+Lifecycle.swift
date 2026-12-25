import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAdapterManagerTests {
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
        _ = await fetchGate.wait(resumeOnCancel: false)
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
    let manager = Support.makeTestAdapterManager(transport: transport)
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

    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.install(claudeEntry) }
    ) { XCTAssertEqual($0 as? HarnessAdapterError, .operationInProgress(.claude)) }

    let codexManifest = try HarnessEngineTestSupport.awaitMain {
      try await manager.install(codexEntry)
    }
    XCTAssertEqual(codexManifest.kind, .codex)

    firstTask.cancel()
    pumpMain(until: { claudeGate.wasCancelled }, "内部 worker へキャンセルが伝播した")
    nextTurn()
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
    var cancelAllDone = false
    let cancelTask = Task { @MainActor in
      await manager.cancelAllAndWait()
      cancelAllDone = true
    }
    pumpMain(until: { fetchGate.wasCancelled }, "cancelAllAndWait が fetchRegistry へキャンセル伝播")
    nextTurn()
    XCTAssertFalse(cancelAllDone, "fetchRegistry 後片付け完了前に cancelAllAndWait は戻らない")
    XCTAssertNil(fetchOutcome, "fetchRegistry も未復帰")
    fetchGate.release()
    pumpMain(until: { cancelAllDone && fetchOutcome != nil }, "release 後に双方完了する")
    cancelTask.cancel()
    if case .failure(let error) = fetchOutcome {
      XCTAssertEqual(error as? HarnessAdapterError, .cancelled)
    } else {
      XCTFail("expected cancelled for fetchRegistry")
    }
  }

  func testCancellationInsideBoundaryNotificationAbortsBeforeMutation() throws {
    let adaptersDir = try harnessAdaptersFolder()
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude))

    let downloadCalled = LockedBox(false)
    let manager = Support.makeTestAdapterManager(
      transport: StubHarnessAdapterHTTPTransport(download: { _, _, _, _ in
        downloadCalled.set(true)
        return 0
      }))

    var uninstallOutcome: Result<Bool, Error>?
    var uninstallTask: Task<Void, Never>?
    uninstallTask = Task { @MainActor in
      do {
        let removed = try await manager.uninstall(.claude) { progress in
          if progress.phase == .removing { uninstallTask?.cancel() }
        }
        uninstallOutcome = .success(removed)
      } catch {
        uninstallOutcome = .failure(error)
      }
    }
    pumpMain(until: { uninstallOutcome != nil }, "uninstall 境界キャンセル後に完了")
    if case .failure(let error) = uninstallOutcome {
      XCTAssertEqual(error as? HarnessAdapterError, .cancelled)
    } else {
      XCTFail("expected cancelled, got \(String(describing: uninstallOutcome))")
    }
    let root = HarnessAdapterPersistence.RootLocation(
      url: adaptersDir, checkParentHarnessDir: false)
    guard case .installed = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: root)
    else {
      return XCTFail(".removing 通知内キャンセルで既存導入物が削除されてはならない")
    }

    var installOutcome: Result<HarnessManagedAdapterManifest, Error>?
    var installTask: Task<Void, Never>?
    let entry = Support.makeBinaryEntry(
      kind: .codex, sha256: String(repeating: "a", count: 64))
    installTask = Task { @MainActor in
      do {
        let m = try await manager.install(entry) { progress in
          if progress.phase == .downloading(bytesReceived: 0, totalBytes: nil) {
            installTask?.cancel()
          }
        }
        installOutcome = .success(m)
      } catch {
        installOutcome = .failure(error)
      }
    }
    pumpMain(until: { installOutcome != nil }, "install 境界キャンセル後に完了")
    if case .failure(let error) = installOutcome {
      XCTAssertEqual(error as? HarnessAdapterError, .cancelled)
    } else {
      XCTFail("expected cancelled, got \(String(describing: installOutcome))")
    }
    XCTAssertFalse(downloadCalled.get(), "境界通知内キャンセル後は downloadFile を呼ばない")
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [])
  }

  func testMonotonicProgressAndResubscribableStateChange() throws {
    let body = "#!/bin/sh\n# " + String(repeating: "x", count: 200) + "\nexit 0\n"
    let zipData = Zip.build([.file("bin/adapter", content: Data(body.utf8), mode: 0o755)])
    let midGate = AsyncGate()
    let transport = StubHarnessAdapterHTTPTransport(download: { _, dest, _, onProgress in
      onProgress(.init(bytesReceived: 0, totalBytes: 100))
      onProgress(.init(bytesReceived: 50, totalBytes: 100))
      _ = await midGate.wait(resumeOnCancel: true)
      onProgress(.init(bytesReceived: 0, totalBytes: 100))
      await MainActor.run {}
      try zipData.write(to: dest)
      onProgress(.init(bytesReceived: Int64(zipData.count), totalBytes: Int64(zipData.count)))
      return Int64(zipData.count)
    })
    let manager = Support.makeTestAdapterManager(transport: transport)
    var firstSubscriberCalls = 0
    var secondSubscriberCalls = 0
    var phases: [HarnessAdapterProgress.Phase] = []
    manager.onStateChange = { _ in firstSubscriberCalls += 1 }

    let entry = Support.makeBinaryEntry(kind: .claude, sha256: Support.sha256Hex(zipData))
    var installOutcome: Result<HarnessManagedAdapterManifest, Error>?
    Task { @MainActor in
      do {
        installOutcome = .success(try await manager.install(entry) { phases.append($0.phase) })
      } catch {
        installOutcome = .failure(error)
      }
    }
    pumpMain(
      until: {
        midGate.hasEntered
          && manager.latestProgress(for: .claude)?.phase
            == .downloading(bytesReceived: 50, totalBytes: 100)
      }, "先頭 0/100 直後の 50/100 進捗が latestProgress に反映された")
    XCTAssertGreaterThan(firstSubscriberCalls, 0)

    manager.onStateChange = { _ in secondSubscriberCalls += 1 }
    XCTAssertEqual(
      manager.latestProgress(for: .claude)?.phase,
      .downloading(bytesReceived: 50, totalBytes: 100))
    midGate.release()
    pumpMain(until: { installOutcome != nil }, "導入が完了した")
    _ = try XCTUnwrap(installOutcome).get()

    XCTAssertGreaterThan(secondSubscriberCalls, 0, "差し替え後の購読者へ完了まで通知される")
    XCTAssertNil(manager.latestProgress(for: .claude), "完了後は latestProgress がクリアされる")
    let fiftyIndex = try XCTUnwrap(
      phases.firstIndex(of: .downloading(bytesReceived: 50, totalBytes: 100)))
    XCTAssertFalse(
      phases[fiftyIndex...].contains(.downloading(bytesReceived: 0, totalBytes: 100)),
      "逆行進捗は破棄される")
    for pair in zip(phases, phases.dropFirst()) {
      XCTAssertTrue(pair.1.isMonotonicAfter(pair.0), "非単調遷移: \(pair.0) -> \(pair.1)")
    }
    XCTAssertTrue(phases.contains(.verifying))
    XCTAssertTrue(phases.contains(.activating))
  }

  func testExtractingPhaseMonotonicityForOptionalTotal() {
    let indeterminate = HarnessAdapterProgress.Phase.extracting(
      entriesProcessed: 3, totalEntries: nil)
    let fixed3 = HarnessAdapterProgress.Phase.extracting(entriesProcessed: 3, totalEntries: 3)
    let fixed5 = HarnessAdapterProgress.Phase.extracting(entriesProcessed: 3, totalEntries: 5)
    XCTAssertTrue(fixed3.isMonotonicAfter(indeterminate))
    XCTAssertFalse(indeterminate.isMonotonicAfter(fixed3))
    XCTAssertFalse(fixed3.isMonotonicAfter(fixed3))
    XCTAssertFalse(fixed3.isMonotonicAfter(fixed5))
  }
}
