import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 世代別不変配置・稼働中保持・`pruneUnusedGenerations()`・状態別許可表・配布切替拒否・
/// `.tar.gz` 経由の管理導入を守る。
extension HarnessAdapterManagerTests {
  /// 稼働中（`isKindInUse == true`）の `update` は旧世代を保持し、稼働中 `uninstall` は
  /// `current.json` と異常エントリのみ除去して `versions/` を保持する。
  /// 非稼働後の `uninstall`（冪等 `false`）または `pruneUnusedGenerations()` で回収される。
  func testInUseRetainsOldGenerationsAndUninstallCleansUnexpectedStrictly() throws {
    let v1Zip = Zip.build([.file("bin/adapter", content: Data("v1".utf8), mode: 0o755)])
    let v2Zip = Zip.build([.file("bin/adapter", content: Data("v2".utf8), mode: 0o755)])
    let blobs = LockedBox([
      "https://example.com/v1.zip": v1Zip,
      "https://example.com/v2.zip": v2Zip,
    ])
    let inUse = LockedBox(false)
    let manager = HarnessAdapterManager(
      transport: makeBlobTransport(blobs), isKindInUse: { $0 == .claude && inUse.get() })
    let adaptersDir = try harnessAdaptersFolder()

    let e1 = Support.makeBinaryEntry(
      kind: .claude, version: "1.0.0", archiveURL: "https://example.com/v1.zip",
      sha256: Support.sha256Hex(v1Zip))
    let e2 = Support.makeBinaryEntry(
      kind: .claude, version: "2.0.0", archiveURL: "https://example.com/v2.zip",
      sha256: Support.sha256Hex(v2Zip))

    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(e1) }
    let gen1 = try Support.currentGenerationDir(for: .claude, in: adaptersDir)

    inUse.set(true)
    _ = try HarnessEngineTestSupport.awaitMain { try await manager.update(using: e2) }
    let gen2 = try Support.currentGenerationDir(for: .claude, in: adaptersDir)
    XCTAssertNotEqual(gen1.lastPathComponent, gen2.lastPathComponent)
    XCTAssertEqual(
      try Data(contentsOf: gen1.appendingPathComponent("payload/bin/adapter")), Data("v1".utf8),
      "稼働中は旧世代ファイルが保持される")
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 2)

    // 稼働中 uninstall: current.json と直下の異常エントリ（ファイル＋ディレクトリ）は除去し versions/ は保持
    let kindDir = adaptersDir.appendingPathComponent("claude", isDirectory: true)
    let strayFile = kindDir.appendingPathComponent("stray.txt")
    let strayDir = kindDir.appendingPathComponent("stray-dir", isDirectory: true)
    try Data("x".utf8).write(to: strayFile)
    try FileManager.default.createDirectory(at: strayDir, withIntermediateDirectories: true)
    try Data("y".utf8).write(to: strayDir.appendingPathComponent("inner"))

    let removedInUse = try HarnessEngineTestSupport.awaitMain {
      try await manager.uninstall(.claude)
    }
    XCTAssertTrue(removedInUse)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: kindDir.appendingPathComponent("current.json").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: strayFile.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: strayDir.path))
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 2, "稼働中 uninstall は世代保持")
    let root = HarnessAdapterPersistence.RootLocation(
      url: adaptersDir, checkParentHarnessDir: false)
    guard case .notInstalled = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: root)
    else {
      return XCTFail("稼働中 uninstall 後は .notInstalled 扱い")
    }

    // 非稼働に戻して再 uninstall すると残存 versions/ ごと撤去され、戻り値は冪等 false
    inUse.set(false)
    let removedAgain = try HarnessEngineTestSupport.awaitMain {
      try await manager.uninstall(.claude)
    }
    XCTAssertFalse(removedAgain, "残存 versions/ のみ回収は冪等 false")
    XCTAssertFalse(FileManager.default.fileExists(atPath: kindDir.path))
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [])
  }

  /// `pruneUnusedGenerations()` が `adapters/` 未作成維持・非稼働時の旧世代/孤立 `.staging`/空 `<kind>` 回収・
  /// 破損種別の証拠保持スキップ・公開操作スロット非干渉・ユーザー操作時の即キャンセル合流を守る。
  func testPruneUnusedGenerationsRespectsInUseCorruptionAndPublicOperationSlot() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let inUseKinds = LockedBox<Set<HarnessAgentKind>>([])
    var stateChanges = 0
    let v2Zip = Zip.build([.file("bin/adapter", content: Data("v2".utf8), mode: 0o755)])
    let blobs = LockedBox(["https://example.com/v2.zip": v2Zip])
    let manager = HarnessAdapterManager(
      transport: makeBlobTransport(blobs), isKindInUse: { inUseKinds.get().contains($0) })
    manager.onStateChange = { _ in stateChanges += 1 }

    // adapters/ 不在時はフォルダを作らない
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations() }
    XCTAssertFalse(FileManager.default.fileExists(atPath: adaptersDir.path))

    // claude: 現行 + stale 1 世代（最初は稼働中で保持 → 非稼働で回収）
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let claudeActive = try Support.currentGenerationDir(for: .claude, in: adaptersDir)
      .lastPathComponent
    let claudeStale = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: claudeStale, withIntermediateDirectories: true)

    // codex: current.json 正常不在 + 残存世代 → 非稼働 prune で versions/ と codex/ ごと除去
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    try FileManager.default.removeItem(at: adaptersDir.appendingPathComponent("codex/current.json"))

    // agy: current.json 破損 → 証拠保持のため stale 世代もスキップ
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .agy, version: "1.0.0"))
    let agyStale = adaptersDir.appendingPathComponent(
      "agy/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: agyStale, withIntermediateDirectories: true)
    try Data("{broken".utf8).write(
      atPathIfNeeded: adaptersDir.appendingPathComponent("agy/current.json"))

    inUseKinds.set([.claude])
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations() }
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 2, "稼働中は保持")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: adaptersDir.appendingPathComponent("codex").path))
    XCTAssertEqual(try versionNames(for: .agy, in: adaptersDir).count, 2, "破損種別はスキップ")
    XCTAssertEqual(stateChanges, 0, "prune は onStateChange を発火しない")
    XCTAssertFalse(manager.isOperationInProgress(for: .claude))
    XCTAssertNil(manager.latestProgress(for: .claude))

    // 非稼働に戻して prune → claude の stale のみ回収
    inUseKinds.set([])
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.claude]) }
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir), [claudeActive])
    XCTAssertEqual(stateChanges, 0)

    // prune 開始直後に同一 kind の install を開始しても .operationInProgress にならず合流して成功する
    let extraStale = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: extraStale, withIntermediateDirectories: true)
    let pruneTask = Task { @MainActor in await manager.pruneUnusedGenerations(for: [.claude]) }
    let e2 = Support.makeBinaryEntry(
      kind: .claude, version: "2.0.0", archiveURL: "https://example.com/v2.zip",
      sha256: Support.sha256Hex(v2Zip))
    let installed = try HarnessEngineTestSupport.awaitMain { try await manager.install(e2) }
    XCTAssertEqual(installed.version, HarnessSemVer(major: 2, minor: 0, patch: 0))
    HarnessEngineTestSupport.awaitMainVoid { await pruneTask.value }
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 1)
  }

  /// `install` / `update` の状態別許可表（ダウングレード拒否・同版新世代再導入・破損および
  /// `S_IFDIR` `current.json` 修復・`.ioFailure` 事前拒否）と `binary → npx` 更新拒否を守る。
  func testEligibilityTableDistributionSwitchAndDirectoryCurrentPointerRepair() throws {
    let zip = Zip.build([.file("bin/adapter", content: Data("bin".utf8), mode: 0o755)])
    let sha = Support.sha256Hex(zip)
    let downloadCount = LockedBox(0)
    let transport = StubHarnessAdapterHTTPTransport(download: { _, dest, _, _ in
      downloadCount.mutate { $0 += 1 }
      try zip.write(to: dest)
      return Int64(zip.count)
    })
    let toolDir = try Support.makeToolchainDir(named: "switch-tool")
    let npxRunner = StubHarnessAdapterNPXRunner { inv in
      let version = inv.pinnedPackage.split(separator: "@").last.map(String.init) ?? "1.0.0"
      try Support.writeNPXPackage(
        in: inv.payloadDirectory,
        spec: .init(
          name: "@scope/claude-acp", version: version, binJSON: #""cli.js""#, entryPath: "cli.js"))
    }
    let manager = HarnessAdapterManager(
      transport: transport, npxRunner: npxRunner, pathProvider: { toolDir.path })
    let adaptersDir = try harnessAdaptersFolder()

    let e1 = Support.makeBinaryEntry(kind: .claude, version: "1.0.0", sha256: sha)
    let e2 = Support.makeBinaryEntry(kind: .claude, version: "2.0.0", sha256: sha)
    let e3 = Support.makeBinaryEntry(kind: .claude, version: "3.0.0", sha256: sha)

    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(e2) }
    let genA = try Support.currentGenerationDir(for: .claude, in: adaptersDir).lastPathComponent

    // install のダウングレードはダウンロード前に拒否
    let beforeDown = downloadCount.get()
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.install(e1) }
    ) {
      XCTAssertEqual(
        $0 as? HarnessAdapterError,
        .downgradeNotAllowed(.claude, installed: e2.version, requested: e1.version))
    }
    XCTAssertEqual(downloadCount.get(), beforeDown, "ダウングレード拒否時は DL しない")

    // install の同版再導入は新世代 UUID で成功
    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(e2) }
    let genB = try Support.currentGenerationDir(for: .claude, in: adaptersDir).lastPathComponent
    XCTAssertNotEqual(genA, genB, "同版再導入でも不変の新世代 UUID が割り当てられる")

    // update の binary -> npx は .unsupportedDistributionSwitch で拒否（runner 未呼出）
    let npxV3 = Support.makeNPXEntry(
      kind: .claude, version: "3.0.0", packageName: "@scope/claude-acp")
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.update(using: npxV3) }
    ) { XCTAssertEqual($0 as? HarnessAdapterError, .unsupportedDistributionSwitch(.claude)) }
    XCTAssertTrue(npxRunner.invocations.get().isEmpty)

    // install なら binary -> npx 許可、その後の update で npx -> binary も許可
    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(npxV3) }
    let e4 = Support.makeBinaryEntry(kind: .claude, version: "4.0.0", sha256: sha)
    _ = try HarnessEngineTestSupport.awaitMain { try await manager.update(using: e4) }

    try assertCorruptAndIOFailureEligibility(
      manager: manager, adaptersDir: adaptersDir, downloadCount: downloadCount,
      repairEntry: e1, upgradeEntry: e3)
  }

  private func assertCorruptAndIOFailureEligibility(
    manager: HarnessAdapterManager,
    adaptersDir: URL,
    downloadCount: LockedBox<Int>,
    repairEntry: HarnessRegistryEntry,
    upgradeEntry: HarnessRegistryEntry
  ) throws {
    // current.json が S_IFDIR の破損: update は DL 前に拒否、install は退避修復成功、uninstall も除去可能
    let curURL = adaptersDir.appendingPathComponent("claude/current.json")
    try FileManager.default.removeItem(at: curURL)
    try FileManager.default.createDirectory(at: curURL, withIntermediateDirectories: true)
    let beforeCorruptUpdate = downloadCount.get()
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.update(using: upgradeEntry) }
    ) {
      guard case .corruptManagedAdapter(.claude, _) = $0 as? HarnessAdapterError else {
        return XCTFail("expected corruptManagedAdapter, got \($0)")
      }
    }
    XCTAssertEqual(downloadCount.get(), beforeCorruptUpdate)

    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(repairEntry) }
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [], "S_IFDIR 退避物も回収される")

    // .ioFailure (EACCES) は install でも DL 開始前に拒否する
    if geteuid() != 0 {
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: curURL.path)
      defer {
        try? FileManager.default.setAttributes(
          [.posixPermissions: 0o600], ofItemAtPath: curURL.path)
      }
      let beforeIO = downloadCount.get()
      XCTAssertThrowsError(
        try HarnessEngineTestSupport.awaitMain { try await manager.install(upgradeEntry) }
      ) {
        guard case .ioFailure = $0 as? HarnessAdapterError else {
          return XCTFail("expected ioFailure on install, got \($0)")
        }
      }
      XCTAssertEqual(downloadCount.get(), beforeIO, "ioFailure 事前拒否時は DL しない")
    }

    try FileManager.default.removeItem(at: curURL)
    try FileManager.default.createDirectory(at: curURL, withIntermediateDirectories: true)
    XCTAssertTrue(
      try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) })
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [])
  }

  /// `.tar.gz` 配布 URL の `install` が安全展開・`0o100` 補完・`totalEntries: nil → 確定` の
  /// 単調進捗遷移を完走する。
  func testTarGzInstallExtractsSetsExecBitAndReportsIndeterminateThenFinalProgress() throws {
    let tarGz = HarnessAdapterTarGzBuilder.buildTarGz([
      HarnessAdapterTarGzBuilder.file(
        "bin/agy-acp", content: Data("#!/bin/sh\necho agy\n".utf8), mode: 0o644)
    ])
    let url = "https://example.com/cli_mac_arm64.tar.gz"
    let manager = HarnessAdapterManager(transport: makeBlobTransport(LockedBox([url: tarGz])))
    let entry = Support.makeBinaryEntry(
      kind: .agy, version: "1.5.22", archiveURL: url, sha256: Support.sha256Hex(tarGz),
      cmd: "bin/agy-acp")
    var phases: [HarnessAdapterProgress.Phase] = []
    let manifest = try HarnessEngineTestSupport.awaitMain {
      try await manager.install(entry) { phases.append($0.phase) }
    }
    XCTAssertEqual(manifest.version, HarnessSemVer(major: 1, minor: 5, patch: 22))
    let cmd = try HarnessAdapterResolver(pathProvider: { "/usr/bin:/bin" })
      .resolveCommand(for: .agy, settings: EffectiveSettings(.init()))
    XCTAssertEqual(access(cmd.executable, X_OK), 0, "0o644 の cmd に 0o100 が補完される")
    XCTAssertEqual(try stagingEntries(in: try harnessAdaptersFolder()), [])

    for pair in zip(phases, phases.dropFirst()) {
      XCTAssertTrue(pair.1.isMonotonicAfter(pair.0), "非単調遷移: \(pair.0) -> \(pair.1)")
    }
    XCTAssertTrue(
      phases.contains {
        if case .extracting(_, nil) = $0 { return true }; return false
      },
      ".tar.gz 展開開始/途中は totalEntries == nil")
    XCTAssertTrue(
      phases.contains {
        if case .extracting(let done, let total?) = $0 { return done > 0 && done == total }
        return false
      }, ".tar.gz 展開完了時は確定総数が通知される")
  }

  private func versionNames(for kind: HarnessAgentKind, in adaptersDir: URL) throws -> [String] {
    let dir = adaptersDir.appendingPathComponent("\(kind.rawValue)/versions", isDirectory: true)
    guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: dir.path)
  }
}

private extension Data {
  func write(atPathIfNeeded url: URL) throws {
    try write(to: url, options: .atomic)
  }
}
