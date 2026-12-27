import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAdapterManagerTests {
  func assertPruneDoesNotOccupyPublicSlotAndJoinsInstall(
    adaptersDir: URL,
    v2Zip: Data
  ) throws {
    let extraStale = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: extraStale, withIntermediateDirectories: true)

    let e2 = Support.makeBinaryEntry(
      kind: .claude, version: "2.0.0", archiveURL: "https://example.com/v2.zip",
      sha256: Support.sha256Hex(v2Zip))
    var calls = 0
    var observedActivePrune = false
    var inProgressDuringPrune: Bool?
    var progressDuringPrune: HarnessAdapterProgress?
    var stateChangesDuringPrune: Int?
    var stateChanges = 0
    var installOutcome: Result<HarnessManagedAdapterManifest, Error>?
    let managerBox = LockedBox<HarnessAdapterManager?>(nil)

    let raceManager = HarnessAdapterManager(
      transport: makeBlobTransport(LockedBox(["https://example.com/v2.zip": v2Zip])),
      isKindInUse: { kind in
        guard kind == .claude else { return false }
        calls += 1
        if calls == 2, !observedActivePrune, let manager = managerBox.get() {
          observedActivePrune = true
          inProgressDuringPrune = manager.isOperationInProgress(for: .claude)
          progressDuringPrune = manager.latestProgress(for: .claude)
          stateChangesDuringPrune = stateChanges
          Task { @MainActor in
            do {
              installOutcome = .success(try await manager.install(e2))
            } catch {
              installOutcome = .failure(error)
            }
          }
        }
        return false
      })
    managerBox.set(raceManager)
    raceManager.onStateChange = { _ in stateChanges += 1 }

    var pruneDone = false
    let pruneTask = Task { @MainActor in
      await raceManager.pruneUnusedGenerations(for: [.claude])
      pruneDone = true
    }
    pumpMain(until: { pruneDone && installOutcome != nil }, "prune と install の合流完了待ち")
    _ = pruneTask

    XCTAssertTrue(observedActivePrune, "activePrunes 登録済みの 2 回目 isKindInUse を通過すること")
    XCTAssertEqual(inProgressDuringPrune, false, "prune 実行中も公開スロットを占有しない")
    XCTAssertNil(progressDuringPrune, "prune 実行中も latestProgress を設定しない")
    XCTAssertEqual(stateChangesDuringPrune, 0, "prune 実行中は onStateChange を発火しない")
    let installed = try XCTUnwrap(installOutcome).get()
    XCTAssertEqual(installed.version, HarnessSemVer(major: 2, minor: 0, patch: 0))
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 1)
  }

  func testPruneSkipsCorruptGenerationOrStrayEntryAndCleansTempDSStoreAndStaging() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let manager = Support.makeTestAdapterManager(transport: StubHarnessAdapterHTTPTransport())

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let claudeActive = try Support.currentGenerationDir(for: .claude, in: adaptersDir)
      .lastPathComponent
    let claudeDir = adaptersDir.appendingPathComponent("claude", isDirectory: true)
    try FileManager.default.createDirectory(
      at: claudeDir.appendingPathComponent("versions/\(UUID().uuidString)"),
      withIntermediateDirectories: true)
    let tmpPointer = claudeDir.appendingPathComponent(".current-\(UUID().uuidString).tmp")
    let regularDS = claudeDir.appendingPathComponent(".DS_Store")
    try Data("{}".utf8).write(to: tmpPointer)
    try Data("ds".utf8).write(to: regularDS)

    let staging = adaptersDir.appendingPathComponent(".staging", isDirectory: true)
    let claudeJob = staging.appendingPathComponent("claude-\(UUID().uuidString)", isDirectory: true)
    let claudeTrash = staging.appendingPathComponent(
      "trash-claude-\(UUID().uuidString)", isDirectory: true)
    let codexJob = staging.appendingPathComponent("codex-\(UUID().uuidString)", isDirectory: true)
    for dir in [claudeJob, claudeTrash, codexJob] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try Data("x".utf8).write(to: dir.appendingPathComponent("f"))
    }

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    let codexGen = try Support.currentGenerationDir(for: .codex, in: adaptersDir)
    try Data("{bad".utf8).write(to: codexGen.appendingPathComponent("manifest.json"))
    try FileManager.default.createDirectory(
      at: adaptersDir.appendingPathComponent("codex/versions/\(UUID().uuidString)"),
      withIntermediateDirectories: true)

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .agy, version: "1.0.0"))
    try Data("stray".utf8).write(to: adaptersDir.appendingPathComponent("agy/stray.txt"))
    try FileManager.default.createDirectory(
      at: adaptersDir.appendingPathComponent("agy/versions/\(UUID().uuidString)"),
      withIntermediateDirectories: true)

    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.claude]) }
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir), [claudeActive])
    XCTAssertFalse(FileManager.default.fileExists(atPath: tmpPointer.path), "独立 FD 再列挙で tmp を回収")
    XCTAssertFalse(FileManager.default.fileExists(atPath: regularDS.path), "通常 .DS_Store を回収")
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [codexJob.lastPathComponent])

    HarnessEngineTestSupport.awaitMainVoid {
      await manager.pruneUnusedGenerations(for: [.codex, .agy])
    }
    XCTAssertEqual(try versionNames(for: .codex, in: adaptersDir).count, 2, "現行世代破損はスキップ")
    XCTAssertEqual(try versionNames(for: .agy, in: adaptersDir).count, 2, "直下異常エントリはスキップ")

    try FileManager.default.removeItem(at: adaptersDir.appendingPathComponent("agy/stray.txt"))
    try FileManager.default.createSymbolicLink(
      atPath: adaptersDir.appendingPathComponent("agy/.DS_Store").path,
      withDestinationPath: "versions")
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.agy]) }
    XCTAssertEqual(try versionNames(for: .agy, in: adaptersDir).count, 2, "symlink .DS_Store はスキップ")

    let fm = FileManager.default
    try fm.removeItem(at: claudeDir.appendingPathComponent("current.json"))
    try Data("ds".utf8).write(to: regularDS)
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.claude]) }
    XCTAssertFalse(fm.fileExists(atPath: claudeDir.path))
  }

  func testUninstallHandlesRegularAndDisallowedDSStoreAndSkipsCaseMismatchPrune() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let inUse = LockedBox(true)
    let manager = HarnessAdapterManager(
      transport: StubHarnessAdapterHTTPTransport(), isKindInUse: { _ in inUse.get() })

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let kindDir = adaptersDir.appendingPathComponent("claude", isDirectory: true)
    try FileManager.default.removeItem(at: kindDir.appendingPathComponent("current.json"))
    let dsURL = kindDir.appendingPathComponent(".DS_Store")
    try Data("ds".utf8).write(to: dsURL)

    let activeRegular = try HarnessEngineTestSupport.awaitMain {
      try await manager.uninstall(.claude)
    }
    XCTAssertFalse(activeRegular, "通常 .DS_Store のみの稼働中 uninstall は false")
    XCTAssertFalse(FileManager.default.fileExists(atPath: dsURL.path), "通常 .DS_Store は削除される")
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 1)

    try FileManager.default.createSymbolicLink(atPath: dsURL.path, withDestinationPath: "versions")
    XCTAssertTrue(try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) })
    XCTAssertFalse(FileManager.default.fileExists(atPath: dsURL.path))

    try FileManager.default.createDirectory(at: dsURL, withIntermediateDirectories: true)
    XCTAssertTrue(try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) })
    XCTAssertFalse(FileManager.default.fileExists(atPath: dsURL.path))
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 1)

    inUse.set(false)
    try Data("ds".utf8).write(to: dsURL)
    XCTAssertFalse(try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) })
    XCTAssertFalse(FileManager.default.fileExists(atPath: kindDir.path))

    let probe = TestScratch.caseDir.appendingPathComponent("prune-ci-probe")
    try Data("1".utf8).write(to: probe)
    guard
      FileManager.default.fileExists(
        atPath: TestScratch.caseDir.appendingPathComponent("PRUNE-CI-PROBE").path)
    else { return }
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    let codexDir = adaptersDir.appendingPathComponent("codex", isDirectory: true)
    try FileManager.default.createDirectory(
      at: codexDir.appendingPathComponent("versions/\(UUID().uuidString)"),
      withIntermediateDirectories: true)
    let tmp = codexDir.appendingPathComponent("tmp-ver")
    try FileManager.default.moveItem(at: codexDir.appendingPathComponent("versions"), to: tmp)
    try FileManager.default.moveItem(at: tmp, to: codexDir.appendingPathComponent("VERSIONS"))
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.codex]) }
    let remaining = try FileManager.default.contentsOfDirectory(
      atPath: codexDir.appendingPathComponent("VERSIONS").path)
    XCTAssertEqual(remaining.count, 2, "VERSIONS/ 表記不一致では prune をスキップする")
  }

  func testPrunePhase2SkipsStagingCleanupWhenKindTurnsUnsafeAndCleansWhenAbsent() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let root = HarnessAdapterPersistence.RootLocation(
      url: adaptersDir, checkParentHarnessDir: false)
    let fm = FileManager.default
    let staging = adaptersDir.appendingPathComponent(".staging", isDirectory: true)

    // Case 1: phase1 通過後（isKindInUse 判定中）に kind が symlink へ差し替わった場合、
    // phase2 は異常を不在と混同せず fail-closed として .staging の孤立掃除をスキップする。
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let claudeDir = adaptersDir.appendingPathComponent("claude", isDirectory: true)
    try fm.createDirectory(
      at: claudeDir.appendingPathComponent("versions/\(UUID().uuidString)"),
      withIntermediateDirectories: true)
    let claudeOrphan = staging.appendingPathComponent(
      "claude-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: claudeOrphan, withIntermediateDirectories: true)
    try Data("orphan".utf8).write(to: claudeOrphan.appendingPathComponent("f"))

    let externalClaude = TestScratch.caseDir.appendingPathComponent(
      "ext-claude-\(UUID().uuidString)", isDirectory: true)
    var claudeCheckedInUse = false
    HarnessEngineTestSupport.awaitMainVoid {
      await HarnessAdapterPersistence.pruneUnusedGenerations(
        for: .claude, in: root,
        isKindInUse: { _ in
          claudeCheckedInUse = true
          try? fm.moveItem(at: claudeDir, to: externalClaude)
          try? fm.createSymbolicLink(at: claudeDir, withDestinationURL: externalClaude)
          return false
        })
    }
    XCTAssertTrue(claudeCheckedInUse, "前提: phase1 を通過して phase2 直前の isKindInUse に入った")
    XCTAssertTrue(
      fm.fileExists(atPath: claudeOrphan.path),
      "phase2 で kind が symlink 等の異常を投げたら fail-closed として .staging 掃除をスキップする")
    let externalVersions = try fm.contentsOfDirectory(
      atPath: externalClaude.appendingPathComponent("versions").path)
    XCTAssertEqual(externalVersions.count, 2, "symlink 先の旧世代には一切触れない")

    // Case 2: 対照として、同じ窓で kind が本当に削除され不在になった場合は .staging を掃除する。
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    let codexDir = adaptersDir.appendingPathComponent("codex", isDirectory: true)
    try fm.createDirectory(
      at: codexDir.appendingPathComponent("versions/\(UUID().uuidString)"),
      withIntermediateDirectories: true)
    let codexOrphan = staging.appendingPathComponent(
      "codex-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: codexOrphan, withIntermediateDirectories: true)
    try Data("orphan".utf8).write(to: codexOrphan.appendingPathComponent("f"))

    var codexCheckedInUse = false
    HarnessEngineTestSupport.awaitMainVoid {
      await HarnessAdapterPersistence.pruneUnusedGenerations(
        for: .codex, in: root,
        isKindInUse: { _ in
          codexCheckedInUse = true
          try? fm.removeItem(at: codexDir)
          return false
        })
    }
    XCTAssertTrue(codexCheckedInUse, "前提: phase1 を通過して phase2 直前の isKindInUse に入った")
    XCTAssertFalse(
      fm.fileExists(atPath: codexOrphan.path),
      "phase2 で kind が正常に不在なら .staging の孤立物を掃除する")
    XCTAssertTrue(
      fm.fileExists(atPath: claudeOrphan.path),
      "他種別の孤立 .staging は掃除されない")
  }

  func testUninstallPhase2FailsClosedWhenKindTurnsIntoSymlinkAndSkipsStagingWhenAbsent() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let root = HarnessAdapterPersistence.RootLocation(
      url: adaptersDir, checkParentHarnessDir: false)
    let fm = FileManager.default

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let claudeDir = adaptersDir.appendingPathComponent("claude", isDirectory: true)
    let externalClaude = TestScratch.caseDir.appendingPathComponent(
      "ext-uninstall-claude-\(UUID().uuidString)", isDirectory: true)
    try assertUninstallPhase2UnsafeManagedPath(kind: .claude, inUse: false, in: root) {
      try? fm.moveItem(at: claudeDir, to: externalClaude)
      try? fm.createSymbolicLink(at: claudeDir, withDestinationURL: externalClaude)
    }
    XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: claudeDir.path), externalClaude.path)
    XCTAssertEqual(
      try fm.contentsOfDirectory(atPath: externalClaude.appendingPathComponent("versions").path)
        .count, 1)

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    let codexDir = adaptersDir.appendingPathComponent("codex", isDirectory: true)
    let stagingDir = adaptersDir.appendingPathComponent(".staging", isDirectory: true)
    if fm.fileExists(atPath: stagingDir.path) { try fm.removeItem(at: stagingDir) }
    var checkedCodex = false
    let removed = try HarnessEngineTestSupport.awaitMain {
      try await HarnessAdapterPersistence.uninstall(
        kind: .codex, in: root,
        isKindInUse: { _ in
          checkedCodex = true
          try? fm.removeItem(at: codexDir)
          return false
        })
    }
    XCTAssertTrue(checkedCodex)
    XCTAssertTrue(removed)
    XCTAssertFalse(fm.fileExists(atPath: stagingDir.path), "kind 不在時は .staging を不要作成しない")
  }

  func testUninstallPhase2RevalidatesVersionsAndStagingForBothInactiveAndActivePaths() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let root = HarnessAdapterPersistence.RootLocation(
      url: adaptersDir, checkParentHarnessDir: false)
    let fm = FileManager.default
    let stagingDir = adaptersDir.appendingPathComponent(".staging", isDirectory: true)

    // 非稼働 Phase 2: kind/versions symlink 化で fail-closed、Phase 1 退避ゴミは catch で回収する
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let claudeDir = adaptersDir.appendingPathComponent("claude", isDirectory: true)
    let claudeCurrent = claudeDir.appendingPathComponent("current.json")
    try fm.removeItem(at: claudeCurrent)
    try fm.createDirectory(at: claudeCurrent, withIntermediateDirectories: true)
    let claudeVersions = claudeDir.appendingPathComponent("versions", isDirectory: true)
    let extInactiveVersions = TestScratch.caseDir.appendingPathComponent(
      "ext-inactive-ver-\(UUID().uuidString)", isDirectory: true)
    try assertUninstallPhase2UnsafeManagedPath(kind: .claude, inUse: false, in: root) {
      try? fm.moveItem(at: claudeVersions, to: extInactiveVersions)
      try? fm.createSymbolicLink(at: claudeVersions, withDestinationURL: extInactiveVersions)
    }
    XCTAssertEqual(
      try fm.destinationOfSymbolicLink(atPath: claudeVersions.path), extInactiveVersions.path)
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [], "Phase 2 失敗時に Phase 1 退避ゴミを回収する")

    // 稼働中 Phase 2: kind/versions symlink 化で fail-closed（異常ディレクトリ無しでも拒否）
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    let codexDir = adaptersDir.appendingPathComponent("codex", isDirectory: true)
    let codexDS = codexDir.appendingPathComponent(".DS_Store")
    try Data("ds".utf8).write(to: codexDS)
    let codexVersions = codexDir.appendingPathComponent("versions", isDirectory: true)
    let extActiveVersions = TestScratch.caseDir.appendingPathComponent(
      "ext-active-ver-\(UUID().uuidString)", isDirectory: true)
    try assertUninstallPhase2UnsafeManagedPath(kind: .codex, inUse: true, in: root) {
      try? fm.moveItem(at: codexVersions, to: extActiveVersions)
      try? fm.createSymbolicLink(at: codexVersions, withDestinationURL: extActiveVersions)
    }
    XCTAssertEqual(
      try fm.destinationOfSymbolicLink(atPath: codexVersions.path), extActiveVersions.path)
    XCTAssertTrue(fm.fileExists(atPath: codexDS.path), "fail-closed 拒否時は残存 .DS_Store を削除しない")

    // 稼働中 Phase 2 および 非稼働 Phase 2（kind 不在）: .staging symlink 化で fail-closed
    for (kind, inUse, removeKind) in [
      (HarnessAgentKind.agy, true, false), (.agy, false, true),
    ] {
      try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: kind, version: "1.0.0"))
      let kindDir = adaptersDir.appendingPathComponent(kind.rawValue, isDirectory: true)
      if fm.fileExists(atPath: stagingDir.path) { try fm.removeItem(at: stagingDir) }
      let extStaging = TestScratch.caseDir.appendingPathComponent(
        "ext-staging-\(UUID().uuidString)", isDirectory: true)
      try fm.createDirectory(at: extStaging, withIntermediateDirectories: true)
      try assertUninstallPhase2UnsafeManagedPath(kind: kind, inUse: inUse, in: root) {
        if removeKind { try? fm.removeItem(at: kindDir) }
        try? fm.createSymbolicLink(at: stagingDir, withDestinationURL: extStaging)
      }
      XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stagingDir.path), extStaging.path)
      try fm.removeItem(at: stagingDir)
    }
  }

  private func assertUninstallPhase2UnsafeManagedPath(
    kind: HarnessAgentKind,
    inUse: Bool,
    in root: HarnessAdapterPersistence.RootLocation,
    file: StaticString = #filePath,
    line: UInt = #line,
    mutate: @escaping @Sendable () -> Void
  ) throws {
    var entered = false
    var thrownError: Error?
    HarnessEngineTestSupport.awaitMainVoid {
      do {
        _ = try await HarnessAdapterPersistence.uninstall(
          kind: kind, in: root,
          isKindInUse: { _ in
            entered = true
            mutate()
            return inUse
          })
      } catch {
        thrownError = error
      }
    }
    XCTAssertTrue(entered, "前提: phase1 を通過して isKindInUse に入った", file: file, line: line)
    guard case .unsafeManagedPath = thrownError as? HarnessAdapterError else {
      return XCTFail(
        "unsafeManagedPath を送出するはずが \(String(describing: thrownError)) だった",
        file: file, line: line)
    }
  }
}
