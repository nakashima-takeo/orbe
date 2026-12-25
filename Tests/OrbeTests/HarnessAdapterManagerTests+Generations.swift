import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAdapterManagerTests {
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

    inUse.set(false)
    let removedAgain = try HarnessEngineTestSupport.awaitMain {
      try await manager.uninstall(.claude)
    }
    XCTAssertFalse(removedAgain, "残存 versions/ のみ回収は冪等 false")
    XCTAssertFalse(FileManager.default.fileExists(atPath: kindDir.path))
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [])
  }

  func testPruneUnusedGenerationsRespectsInUseCorruptionAndPublicOperationSlot() throws {
    let adaptersDir = try harnessAdaptersFolder()
    let inUseKinds = LockedBox<Set<HarnessAgentKind>>([])
    var stateChanges = 0
    let v2Zip = Zip.build([.file("bin/adapter", content: Data("v2".utf8), mode: 0o755)])
    let blobs = LockedBox(["https://example.com/v2.zip": v2Zip])
    let manager = HarnessAdapterManager(
      transport: makeBlobTransport(blobs), isKindInUse: { inUseKinds.get().contains($0) })
    manager.onStateChange = { _ in stateChanges += 1 }

    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations() }
    XCTAssertFalse(FileManager.default.fileExists(atPath: adaptersDir.path))

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude, version: "1.0.0"))
    let claudeActive = try Support.currentGenerationDir(for: .claude, in: adaptersDir)
      .lastPathComponent
    let claudeStale = adaptersDir.appendingPathComponent(
      "claude/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: claudeStale, withIntermediateDirectories: true)

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex, version: "1.0.0"))
    try FileManager.default.removeItem(at: adaptersDir.appendingPathComponent("codex/current.json"))

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .agy, version: "1.0.0"))
    let agyStale = adaptersDir.appendingPathComponent(
      "agy/versions/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: agyStale, withIntermediateDirectories: true)
    try Data("{broken".utf8).write(
      to: adaptersDir.appendingPathComponent("agy/current.json"), options: .atomic)

    inUseKinds.set([.claude])
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations() }
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir).count, 2, "稼働中は保持")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: adaptersDir.appendingPathComponent("codex").path))
    XCTAssertEqual(try versionNames(for: .agy, in: adaptersDir).count, 2, "破損種別はスキップ")
    XCTAssertEqual(stateChanges, 0, "prune は onStateChange を発火しない")
    XCTAssertFalse(manager.isOperationInProgress(for: .claude))
    XCTAssertNil(manager.latestProgress(for: .claude))

    inUseKinds.set([])
    HarnessEngineTestSupport.awaitMainVoid { await manager.pruneUnusedGenerations(for: [.claude]) }
    XCTAssertEqual(try versionNames(for: .claude, in: adaptersDir), [claudeActive])
    XCTAssertEqual(stateChanges, 0)

    try assertPruneDoesNotOccupyPublicSlotAndJoinsInstall(
      adaptersDir: adaptersDir, v2Zip: v2Zip)
  }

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
    let manager = Support.makeTestAdapterManager(
      transport: transport, npxRunner: npxRunner, pathProvider: { toolDir.path })
    let adaptersDir = try harnessAdaptersFolder()

    let e1 = Support.makeBinaryEntry(kind: .claude, version: "1.0.0", sha256: sha)
    let e2 = Support.makeBinaryEntry(kind: .claude, version: "2.0.0", sha256: sha)
    let e3 = Support.makeBinaryEntry(kind: .claude, version: "3.0.0", sha256: sha)

    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(e2) }
    let genA = try Support.currentGenerationDir(for: .claude, in: adaptersDir).lastPathComponent

    let beforeDown = downloadCount.get()
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.install(e1) }
    ) {
      XCTAssertEqual(
        $0 as? HarnessAdapterError,
        .downgradeNotAllowed(.claude, installed: e2.version, requested: e1.version))
    }
    XCTAssertEqual(downloadCount.get(), beforeDown, "ダウングレード拒否時は DL しない")

    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(e2) }
    let genB = try Support.currentGenerationDir(for: .claude, in: adaptersDir).lastPathComponent
    XCTAssertNotEqual(genA, genB, "同版再導入でも不変の新世代 UUID が割り当てられる")

    let npxV3 = Support.makeNPXEntry(
      kind: .claude, version: "3.0.0", packageName: "@scope/claude-acp")
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.update(using: npxV3) }
    ) { XCTAssertEqual($0 as? HarnessAdapterError, .unsupportedDistributionSwitch(.claude)) }
    XCTAssertTrue(npxRunner.invocations.get().isEmpty)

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

  func testTarGzInstallExtractsSetsExecBitAndReportsIndeterminateThenFinalProgress() throws {
    let tarGz = HarnessAdapterTarGzBuilder.buildTarGz([
      HarnessAdapterTarGzBuilder.file(
        "bin/agy-acp", content: Data("#!/bin/sh\necho agy\n".utf8), mode: 0o644)
    ])
    let url = "https://example.com/cli_mac_arm64.tar.gz"
    let manager = Support.makeTestAdapterManager(
      transport: makeBlobTransport(LockedBox([url: tarGz])))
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

  func versionNames(for kind: HarnessAgentKind, in adaptersDir: URL) throws -> [String] {
    let dir = adaptersDir.appendingPathComponent("\(kind.rawValue)/versions", isDirectory: true)
    guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: dir.path)
  }
}
