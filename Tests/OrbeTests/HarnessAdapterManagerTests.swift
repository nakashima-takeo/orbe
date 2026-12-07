import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterManager` の `binary`/`npx` 導入・`0o555` 旧版からの原子的更新・失敗時ロールバック・
/// 安全削除境界・排他制御・構造化キャンセル合流・単調進捗・通信隔離を守る。
///
/// 壊れると何が起きるか: 導入/更新失敗で既存の稼働中アダプタが破壊される、
/// `0o555` ディレクトリを含む旧版の更新で交換済みなのに失敗扱いになる、
/// 削除が他種別や会話 DB（`harness/conversations/`）へ波及する、
/// キャンセル直後の再試行が排他エラーで弾かれる、またはテスト中に外部通信が発生する。
@MainActor
final class HarnessAdapterManagerTests: OrbeTestCase {
  typealias Support = HarnessAdapterTestSupport
  typealias Zip = HarnessTestZipBuilder

  /// `binary` の新規導入（`0o100` 補完・一時物削除）・`0o555` 旧版からの原子的更新・
  /// 検証失敗（SHA-256 不一致/zip-slip/`cmd` 不在/同版/旧版）での既存導入物非破壊を守る。
  func testBinaryInstallUpdateWithReadOnlyOldVersionAndFailureRollback() throws {
    let v1Zip = Zip.build([
      .file("bin/adapter", content: Data("#!/bin/sh\necho v1\n".utf8), mode: 0o644)
    ])
    let v2Zip = Zip.build([
      .file("bin/adapter", content: Data("#!/bin/sh\necho v2\n".utf8), mode: 0o755)
    ])
    let badZip = Zip.build([.file("../escape", content: Data("x".utf8))])
    let noCmdZip = Zip.build([.file("bin/other", content: Data("x".utf8), mode: 0o755)])
    let blobs = LockedBox<[String: Data]>([
      "https://example.com/v1.zip": v1Zip,
      "https://example.com/v2.zip": v2Zip,
      "https://example.com/bad.zip": badZip,
      "https://example.com/nocmd.zip": noCmdZip,
    ])
    let manager = Support.makeTestAdapterManager(transport: makeBlobTransport(blobs))
    let adaptersDir = try harnessAdaptersFolder()

    let e1 = Support.makeBinaryEntry(
      kind: .claude, version: "1.0.0", archiveURL: "https://example.com/v1.zip",
      sha256: Support.sha256Hex(v1Zip))
    // 未導入時の update は拒否
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.update(using: e1) }
    ) {
      XCTAssertEqual($0 as? HarnessAdapterError, .adapterNotInstalled(.claude))
    }

    let m1 = try HarnessEngineTestSupport.awaitMain { try await manager.install(e1) }
    XCTAssertEqual(m1.version, HarnessSemVer(major: 1, minor: 0, patch: 0))
    let cmd1 = try HarnessAdapterResolver(pathProvider: { "/usr/bin:/bin" })
      .resolveCommand(for: .claude, settings: EffectiveSettings(.init()))
    XCTAssertEqual(access(cmd1.executable, X_OK), 0, "0o644 の cmd に 0o100 が補完される")
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [], ".staging に残骸なし")

    // 旧版配下に 0o555 読取専用ディレクトリを置いて更新（replaceItemAt 破綻ケース）
    let roDir = try currentPayloadURL(for: .claude, in: adaptersDir, relative: "ro")
    try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: roDir.appendingPathComponent("locked"))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)

    let e2 = Support.makeBinaryEntry(
      kind: .claude, version: "2.0.0", archiveURL: "https://example.com/v2.zip",
      sha256: Support.sha256Hex(v2Zip))
    let m2 = try HarnessEngineTestSupport.awaitMain { try await manager.update(using: e2) }
    XCTAssertEqual(m2.version, HarnessSemVer(major: 2, minor: 0, patch: 0))
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [], "0o555 旧版も FD 相対で回収される")

    assertBinaryUpdateFailures(
      manager: manager, e1: e1, e2: e2, blobs: .init(v2: v2Zip, bad: badZip, noCmd: noCmdZip))
    let body = try String(
      contentsOf: currentPayloadURL(for: .claude, in: adaptersDir, relative: "bin/adapter"),
      encoding: .utf8)
    XCTAssertTrue(body.contains("echo v2"), "失敗後も v2 が維持される")
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [])
  }

  /// `npx` のバージョン固定導入・更新失敗時の直前版維持・背景スレッドでの `pathProvider` 評価・
  /// `node`/`npm` 欠落時の `.missingNodeToolchain` を守る。
  func testNPXInstallUpdateRollbackAndMissingToolchain() throws {
    let missingDir = try Support.makeToolchainDir(
      named: "no-npm", includeNode: true, includeNpm: false)
    let missingMgr = Support.makeTestAdapterManager(
      npxRunner: StubHarnessAdapterNPXRunner { _ in XCTFail("ツール欠落時は runner を呼ばない") },
      pathProvider: { missingDir.path })
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain {
        try await missingMgr.install(Support.makeNPXEntry(version: "1.0.0"))
      }
    ) { error in
      XCTAssertEqual(error as? HarnessAdapterError, .missingNodeToolchain(missing: ["npm"]))
    }

    let toolDir = try Support.makeToolchainDir(named: "full-tool")
    let pathCheckedOnMain = LockedBox<Bool?>(nil)
    let mode = LockedBox("v1")
    let runner = makeModeNPXRunner(mode: mode)
    let manager = Support.makeTestAdapterManager(
      npxRunner: runner,
      pathProvider: {
        pathCheckedOnMain.set(Thread.isMainThread)
        return toolDir.path
      })

    let manifest = try HarnessEngineTestSupport.awaitMain {
      try await manager.install(Support.makeNPXEntry(version: "1.0.0", args: ["--stdio"]))
    }
    XCTAssertEqual(pathCheckedOnMain.get(), false, "背景スレッドで pathProvider を評価する")
    XCTAssertEqual(runner.invocations.get().first?.pinnedPackage, "@scope/codex-acp@1.0.0")
    XCTAssertEqual(manifest.version, HarnessSemVer(major: 1, minor: 0, patch: 0))

    let resolved = try HarnessAdapterResolver(pathProvider: { toolDir.path })
      .resolveCommand(for: .codex, settings: EffectiveSettings(.init()))
    XCTAssertEqual(resolved.executable, toolDir.appendingPathComponent("node").path)
    XCTAssertEqual(resolved.arguments.last, "--stdio")

    assertNPXUpdateFailures(manager: manager, mode: mode)
    let adaptersDir = try harnessAdaptersFolder()
    let entryBody = try String(
      contentsOf: currentPayloadURL(
        for: .codex, in: adaptersDir, relative: "node_modules/@scope/codex-acp/dist/index.js"),
      encoding: .utf8)
    XCTAssertEqual(entryBody, "// v1\n")
    XCTAssertEqual(try stagingEntries(in: adaptersDir), [])
  }

  /// `uninstall` は未導入で冪等 `false`、導入済みで対象種別（`0o555` 含む）と同一種別の孤立 `.staging` のみ削除し、
  /// 他種別・兄弟 `harness/conversations/` に触れない。symlink は `.unsafeManagedPath` で拒否しリンク先も保護する。
  func testUninstallScopeIdempotencyAndSymlinkSafety() throws {
    let manager = Support.makeTestAdapterManager()
    let removedEmpty = try HarnessEngineTestSupport.awaitMain {
      try await manager.uninstall(.claude)
    }
    XCTAssertFalse(removedEmpty)

    let adaptersDir = try harnessAdaptersFolder()
    let convDir = try harnessConversationsFolder()
    try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)
    let convSentinel = convDir.appendingPathComponent("keep.sqlite")
    try Data("db".utf8).write(to: convSentinel)

    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .claude))
    let roDir = try currentPayloadURL(for: .claude, in: adaptersDir, relative: "ro")
    try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: roDir.appendingPathComponent("locked"))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
    try Support.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex))

    let stagingDir = adaptersDir.appendingPathComponent(".staging", isDirectory: true)
    let orphanClaude = stagingDir.appendingPathComponent("claude-old", isDirectory: true)
    let orphanTrash = stagingDir.appendingPathComponent("trash-claude-old", isDirectory: true)
    let orphanCodex = stagingDir.appendingPathComponent("codex-keep", isDirectory: true)
    for d in [orphanClaude, orphanTrash, orphanCodex] {
      try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    }

    let removed = try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) }
    XCTAssertTrue(removed)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: adaptersDir.appendingPathComponent("claude").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: orphanClaude.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: orphanTrash.path))
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: adaptersDir.appendingPathComponent("codex").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: orphanCodex.path))
    XCTAssertEqual(try stagingEntries(in: adaptersDir), ["codex-keep"])
    XCTAssertEqual(try Data(contentsOf: convSentinel), Data("db".utf8))

    try assertSymlinkRejectedForUninstallAndInstall(manager: manager, in: adaptersDir)
  }

  private struct UpdateFailureCase {
    let label: String
    let entry: HarnessRegistryEntry
    let matches: (HarnessAdapterError) -> Bool
  }

  private struct BinaryUpdateBlobs {
    let v2: Data
    let bad: Data
    let noCmd: Data
  }

  private func assertBinaryUpdateFailures(
    manager: HarnessAdapterManager,
    e1: HarnessRegistryEntry,
    e2: HarnessRegistryEntry,
    blobs: BinaryUpdateBlobs
  ) {
    let badSHA = String(repeating: "0", count: 64)
    let actualV2SHA = Support.sha256Hex(blobs.v2)
    let cases: [UpdateFailureCase] = [
      .init(
        label: "SHA-256 不一致",
        entry: Support.makeBinaryEntry(
          kind: .claude, version: "3.0.0", archiveURL: "https://example.com/v2.zip", sha256: badSHA),
        matches: { $0 == .checksumMismatch(expected: badSHA, actual: actualV2SHA) }),
      .init(
        label: "zip-slip パス脱出",
        entry: Support.makeBinaryEntry(
          kind: .claude, version: "3.0.0", archiveURL: "https://example.com/bad.zip",
          sha256: Support.sha256Hex(blobs.bad)),
        matches: {
          if case .invalidRelativePath = $0 { return true }; return false
        }),
      .init(
        label: "cmd 不在",
        entry: Support.makeBinaryEntry(
          kind: .claude, version: "3.0.0", archiveURL: "https://example.com/nocmd.zip",
          sha256: Support.sha256Hex(blobs.noCmd)),
        matches: {
          if case .invalidRelativePath(let d) = $0 { return !d.contains("シンボリックリンク") }
          return false
        }),
      .init(
        label: "同版更新", entry: e2,
        matches: { $0 == .alreadyUpToDate(.claude, installed: e2.version, requested: e2.version) }),
      .init(
        label: "ダウングレード更新", entry: e1,
        matches: {
          $0 == .downgradeNotAllowed(.claude, installed: e2.version, requested: e1.version)
        }),
    ]
    for item in cases {
      XCTAssertThrowsError(
        try HarnessEngineTestSupport.awaitMain { try await manager.update(using: item.entry) },
        item.label
      ) { error in
        guard let adapter = error as? HarnessAdapterError, item.matches(adapter) else {
          return XCTFail("\(item.label): 予期しないエラー \(error)")
        }
      }
    }
  }

  private func assertNPXUpdateFailures(manager: HarnessAdapterManager, mode: LockedBox<String>) {
    let cases: [(String, (HarnessAdapterError) -> Bool)] = [
      (
        "wrong-version",
        {
          if case .invalidInstalledPackage = $0 { return true }; return false
        }
      ),
      (
        "runner-error",
        {
          if case .packageInstallFailed = $0 { return true }; return false
        }
      ),
    ]
    for (failMode, matches) in cases {
      mode.set(failMode)
      XCTAssertThrowsError(
        try HarnessEngineTestSupport.awaitMain {
          try await manager.update(using: Support.makeNPXEntry(version: "2.0.0"))
        }, failMode
      ) { error in
        guard let adapter = error as? HarnessAdapterError, matches(adapter) else {
          return XCTFail("\(failMode): 予期しないエラー \(error)")
        }
      }
    }
  }

  private func assertSymlinkRejectedForUninstallAndInstall(
    manager: HarnessAdapterManager, in adaptersDir: URL
  ) throws {
    let outsideDir = TestScratch.caseDir.appendingPathComponent(
      "outside-agy/agy", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
    let outsideFile = outsideDir.appendingPathComponent("secret.txt")
    try Data("safe".utf8).write(to: outsideFile)
    let agyLink = adaptersDir.appendingPathComponent("agy")
    try FileManager.default.createSymbolicLink(at: agyLink, withDestinationURL: outsideDir)

    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.agy) }
    ) {
      if case .unsafeManagedPath = $0 as? HarnessAdapterError { return }
      XCTFail("expected unsafeManagedPath, got \($0)")
    }

    let downloadCalled = LockedBox(false)
    let installManager = Support.makeTestAdapterManager(
      transport: StubHarnessAdapterHTTPTransport(download: { _, _, _, _ in
        downloadCalled.set(true)
        return 0
      }))
    let agyEntry = Support.makeBinaryEntry(
      kind: .agy, archiveURL: "https://example.com/agy.zip",
      sha256: String(repeating: "a", count: 64))
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain { try await installManager.install(agyEntry) }
    ) {
      if case .unsafeManagedPath = $0 as? HarnessAdapterError { return }
      XCTFail("install も unsafeManagedPath を期待, got \($0)")
    }
    XCTAssertFalse(downloadCalled.get(), "非ディレクトリ異常はダウンロード開始前に拒否される")
    XCTAssertEqual(try stagingEntries(in: adaptersDir), ["codex-keep"])
    XCTAssertEqual(try Data(contentsOf: outsideFile), Data("safe".utf8))
    var st = stat()
    XCTAssertEqual(lstat(agyLink.path, &st), 0)
    XCTAssertEqual(st.st_mode & S_IFMT, S_IFLNK)
  }

  private func makeModeNPXRunner(mode: LockedBox<String>) -> StubHarnessAdapterNPXRunner {
    StubHarnessAdapterNPXRunner { inv in
      switch mode.get() {
      case "v1":
        try Support.writeNPXPackage(
          in: inv.payloadDirectory,
          spec: .init(
            name: "@scope/codex-acp", version: "1.0.0", binJSON: #""dist/index.js""#,
            entryPath: "dist/index.js", entryBody: "// v1\n"))
      case "wrong-version":
        try Support.writeNPXPackage(
          in: inv.payloadDirectory,
          spec: .init(
            name: "@scope/codex-acp", version: "9.9.9", binJSON: #""dist/index.js""#,
            entryPath: "dist/index.js"))
      default:
        throw HarnessAdapterError.packageInstallFailed("simulated")
      }
    }
  }

  func makeBlobTransport(_ blobs: LockedBox<[String: Data]>) -> StubHarnessAdapterHTTPTransport {
    StubHarnessAdapterHTTPTransport(download: { url, dest, _, onProgress in
      guard let data = blobs.get()[url.absoluteString] else {
        throw HarnessAdapterError.httpError(statusCode: 404)
      }
      try data.write(to: dest)
      onProgress(.init(bytesReceived: Int64(data.count), totalBytes: Int64(data.count)))
      return Int64(data.count)
    })
  }

  private func currentPayloadURL(
    for kind: HarnessAgentKind, in adaptersDir: URL, relative: String
  ) throws -> URL {
    try Support.currentGenerationDir(for: kind, in: adaptersDir)
      .appendingPathComponent("payload/\(relative)")
  }

  func stagingEntries(in adaptersDir: URL) throws -> [String] {
    let staging = adaptersDir.appendingPathComponent(".staging", isDirectory: true)
    guard FileManager.default.fileExists(atPath: staging.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: staging.path)
  }
}
