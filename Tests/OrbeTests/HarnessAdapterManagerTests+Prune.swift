import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `pruneUnusedGenerations()` の現行世代破損・異常配置スキップ、`rewinddir` 連動の一時ファイル回収、
/// 孤立 `.staging` 分別回収、`.DS_Store` の `prune`/`uninstall` 契約、および `prune` 実行中の
/// 公開スロット非占有・`install` 合流を守る。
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
        // 1 回目は activePrunes 登録前、2 回目は activePrunes 登録済み・実行中時点。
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

  /// `pruneUnusedGenerations()` が (1) 現行世代破損スキップ、(2) 直下異常エントリ・非通常 `.DS_Store` スキップ、
  /// (3) 同一 `kindFD` 再列挙での正準 `.current-<UUID>.tmp` / 通常 `.DS_Store` 回収、
  /// (4) 孤立 `.staging` の自種別回収・他種別保持、(5) `VERSIONS/` 表記不一致スキップを守る。
  func testPruneSkipsCorruptGenerationOrStrayEntryAndCleansTempDSStoreAndStaging() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let manager = Support.makeTestAdapterManager(transport: StubHarnessAdapterHTTPTransport())

    // claude: 正常現行 + stale + 正準 .current-<UUID>.tmp + 通常 .DS_Store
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

    // 孤立 .staging: 自種別（claude-*, trash-claude-*）は回収、他種別（codex-*）は保持
    let staging = adaptersDir.appendingPathComponent(".staging", isDirectory: true)
    let claudeJob = staging.appendingPathComponent("claude-\(UUID().uuidString)", isDirectory: true)
    let claudeTrash = staging.appendingPathComponent(
      "trash-claude-\(UUID().uuidString)", isDirectory: true)
    let codexJob = staging.appendingPathComponent("codex-\(UUID().uuidString)", isDirectory: true)
    for dir in [claudeJob, claudeTrash, codexJob] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try Data("x".utf8).write(to: dir.appendingPathComponent("f"))
    }

    // codex: current.json 正常だが現行世代 manifest.json が破損 → stale 保持スキップ
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    let codexGen = try Support.currentGenerationDir(for: .codex, in: adaptersDir)
    try Data("{bad".utf8).write(to: codexGen.appendingPathComponent("manifest.json"))
    try FileManager.default.createDirectory(
      at: adaptersDir.appendingPathComponent("codex/versions/\(UUID().uuidString)"),
      withIntermediateDirectories: true)

    // agy: current.json 正常だが直下に異常ファイル → stale 保持スキップ
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .agy, version: "1.0.0"))
    try Data("stray".utf8).write(to: adaptersDir.appendingPathComponent("agy/stray.txt"))
    try FileManager.default.createDirectory(
      at: adaptersDir.appendingPathComponent("agy/versions/\(UUID().uuidString)"),
      withIntermediateDirectories: true)

    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.claude]) }
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir), [claudeActive])
    XCTAssertFalse(FileManager.default.fileExists(atPath: tmpPointer.path), "rewinddir で tmp を回収")
    XCTAssertFalse(FileManager.default.fileExists(atPath: regularDS.path), "通常 .DS_Store を回収")
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [codexJob.lastPathComponent])

    HarnessEngineTestSupport.awaitMainVoid {
      await manager.pruneUnusedGenerations(for: [.codex, .agy])
    }
    XCTAssertEqual(try versionNames(for: .codex, in: adaptersDir).count, 2, "現行世代破損はスキップ")
    XCTAssertEqual(try versionNames(for: .agy, in: adaptersDir).count, 2, "直下異常エントリはスキップ")

    // agy: stray.txt を外して symlink .DS_Store に差し替えてもスキップ
    try FileManager.default.removeItem(at: adaptersDir.appendingPathComponent("agy/stray.txt"))
    try FileManager.default.createSymbolicLink(
      atPath: adaptersDir.appendingPathComponent("agy/.DS_Store").path,
      withDestinationPath: "versions")
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.agy]) }
    XCTAssertEqual(try versionNames(for: .agy, in: adaptersDir).count, 2, "symlink .DS_Store はスキップ")

    // current.json 不在＋通常 .DS_Store のみ → 空 <kind>/ ごと除去
    let fm = FileManager.default
    try fm.removeItem(at: claudeDir.appendingPathComponent("current.json"))
    try Data("ds".utf8).write(to: regularDS)
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.claude]) }
    XCTAssertFalse(fm.fileExists(atPath: claudeDir.path))
  }

  /// `uninstall` が通常ファイル `.DS_Store` のみ残存時は除去しつつ冪等 `false` を返し、
  /// symlink / ディレクトリ `.DS_Store` は異常エントリとして厳格除去し `true` を返す。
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

    // symlink .DS_Store とディレクトリ .DS_Store は異常扱い（true 返却・厳格除去・versions/ 保持）
    try FileManager.default.createSymbolicLink(atPath: dsURL.path, withDestinationPath: "versions")
    XCTAssertTrue(try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) })
    XCTAssertFalse(FileManager.default.fileExists(atPath: dsURL.path))

    try FileManager.default.createDirectory(at: dsURL, withIntermediateDirectories: true)
    XCTAssertTrue(try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) })
    XCTAssertFalse(FileManager.default.fileExists(atPath: dsURL.path))
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 1)

    // 非稼働で通常 .DS_Store のみ残存 -> <kind>/ ごと撤去しつつ false
    inUse.set(false)
    try Data("ds".utf8).write(to: dsURL)
    XCTAssertFalse(try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) })
    XCTAssertFalse(FileManager.default.fileExists(atPath: kindDir.path))

    // case-insensitive APFS 上の VERSIONS/ では prune がスキップする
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
}
