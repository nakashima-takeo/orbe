import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `current.json` / `manifest.json` サイズ上限ちょうど境界、不在時 `.retry` 優先、
/// `.DS_Store` と `.present` 時未許可エントリ統一、case-insensitive APFS 上の実名一致と修復、
/// および `versionsFD` `DirectoryID` 保護を守る。
extension HarnessAdapterPersistenceVerifyTests {
  /// `current.json`（64 KiB）と `manifest.json`（1 MiB）の上限ちょうどは `.installed` として受理する。
  func testExactMaxPointerAndManifestSizesAreAccepted() throws {
    let root = try freshRoot("exact-sizes")
    try Support.seedManagedBinary(in: root.url, seed: .init(kind: .claude))
    let ptrURL = root.url.appendingPathComponent("claude/current.json")
    let ptrData = try Data(contentsOf: ptrURL)
    try (ptrData + Data(repeating: 0x20, count: 64 * 1024 - ptrData.count)).write(to: ptrURL)

    let genDir = try Support.currentGenerationDir(for: .claude, in: root.url)
    let manURL = genDir.appendingPathComponent("manifest.json")
    let manData = try Data(contentsOf: manURL)
    try (manData + Data(repeating: 0x20, count: 1024 * 1024 - manData.count)).write(to: manURL)

    guard case .installed = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: root)
    else {
      return XCTFail("上限ちょうどの current.json / manifest.json は .installed を期待")
    }
  }

  /// `classifyAbsentCurrentPointer` が `.notInstalled`・`.retry`（異常ファイル共存時も優先）・
  /// `.corrupt`（`Current.json` 大小文字違い含む）を決定論的に返す。
  func testClassifyAbsentCurrentPointerHandlesRetryPriorityAndCorrupt() throws {
    let kindDir = TestScratch.caseDir.appendingPathComponent("classify-absent", isDirectory: true)
    try FileManager.default.createDirectory(
      at: kindDir.appendingPathComponent("versions"), withIntermediateDirectories: true)
    try Data("{}".utf8).write(
      to: kindDir.appendingPathComponent(".current-\(UUID().uuidString).tmp"))
    try Data("ds".utf8).write(to: kindDir.appendingPathComponent(".DS_Store"))

    let kindFD = Darwin.open(kindDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(kindFD, 0)
    defer { Darwin.close(kindFD) }

    guard
      case .notInstalled = HarnessAdapterPersistence.classifyAbsentCurrentPointer(
        kindFD: kindFD, kind: .claude)
    else {
      return XCTFail("versions + 正準 tmp + 通常 .DS_Store は .notInstalled を期待")
    }

    let curURL = kindDir.appendingPathComponent("current.json")
    try Data("{}".utf8).write(to: curURL)
    guard
      case .retry = HarnessAdapterPersistence.classifyAbsentCurrentPointer(
        kindFD: kindFD, kind: .claude)
    else {
      return XCTFail("current.json 並行出現時は .retry を期待")
    }

    let strayURL = kindDir.appendingPathComponent("stray.txt")
    try Data("x".utf8).write(to: strayURL)
    guard
      case .retry = HarnessAdapterPersistence.classifyAbsentCurrentPointer(
        kindFD: kindFD, kind: .claude)
    else {
      return XCTFail("current.json と異常ファイル共存時は .retry を優先すべき")
    }

    try FileManager.default.removeItem(at: curURL)
    guard
      case .corrupt(.corruptManagedAdapter(.claude, _)) =
        HarnessAdapterPersistence.classifyAbsentCurrentPointer(kindFD: kindFD, kind: .claude)
    else {
      return XCTFail("current.json 不在＋異常ファイルは .corrupt を期待")
    }

    try FileManager.default.removeItem(at: strayURL)
    try Data("{}".utf8).write(to: kindDir.appendingPathComponent("Current.json"))
    guard
      case .corrupt(.corruptManagedAdapter(.claude, _)) =
        HarnessAdapterPersistence.classifyAbsentCurrentPointer(kindFD: kindFD, kind: .claude)
    else {
      return XCTFail("Current.json（大小文字違い）は .retry でなく .corrupt を期待")
    }
  }

  /// 通常ファイル `.DS_Store` のみ許容し、symlink/ディレクトリ `.DS_Store` と
  /// `current.json` 存在時の未許可エントリはいずれも fail-closed（`.corrupt`）で拒否する。
  func testDSStoreAndPresentUnexpectedEntriesEnforceFailClosedPolicy() throws {
    let okRoot = try freshRoot("ds-regular")
    try Support.seedManagedBinary(in: okRoot.url, seed: .init(kind: .claude))
    let okKind = okRoot.url.appendingPathComponent("claude", isDirectory: true)
    try Data("ds".utf8).write(to: okKind.appendingPathComponent(".DS_Store"))
    try Data("{}".utf8).write(
      to: okKind.appendingPathComponent(".current-\(UUID().uuidString).tmp"))
    guard case .installed = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: okRoot)
    else {
      return XCTFail("current.json 存在時の通常 .DS_Store と正準 tmp は許容")
    }
    try FileManager.default.removeItem(at: okKind.appendingPathComponent("current.json"))
    guard
      case .notInstalled = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: okRoot)
    else {
      return XCTFail("current.json 不在時の通常 .DS_Store は .notInstalled")
    }

    for removeCurrent in [false, true] {
      for isDir in [false, true] {
        let label = "ds-\(removeCurrent ? "absent" : "present")-\(isDir ? "dir" : "sym")"
        let root = try freshRoot(label)
        try Support.seedManagedBinary(in: root.url, seed: .init(kind: .claude))
        let kindDir = root.url.appendingPathComponent("claude", isDirectory: true)
        if removeCurrent {
          try FileManager.default.removeItem(at: kindDir.appendingPathComponent("current.json"))
        }
        let dsURL = kindDir.appendingPathComponent(".DS_Store")
        if isDir {
          try FileManager.default.createDirectory(at: dsURL, withIntermediateDirectories: true)
        } else {
          try FileManager.default.createSymbolicLink(
            atPath: dsURL.path, withDestinationPath: "versions")
        }
        assertLookupCorrupt(for: .claude, in: root, label: label)
      }
    }

    for (label, name) in [
      ("present-stray", "stray.txt"),
      ("present-lower-tmp", ".current-\(UUID().uuidString.lowercased()).tmp"),
    ] {
      let root = try freshRoot(label)
      try Support.seedManagedBinary(in: root.url, seed: .init(kind: .claude))
      try Data("x".utf8).write(to: root.url.appendingPathComponent("claude/\(name)"))
      assertLookupCorrupt(for: .claude, in: root, label: label)
    }
  }

  /// case-insensitive APFS 上で `VERSIONS/`・`<KIND>/`・`HARNESS/`・`ADAPTERS/`・`Current.json` の
  /// 表記不一致を fail-closed 検出し、`Current.json` 修復時の小文字正規化と `versionsFD` 保護を守る。
  @MainActor
  func testCaseInsensitiveSkeletonNameChecksRepairAndVersionsFDProtection() throws {
    let probe = TestScratch.caseDir.appendingPathComponent("ci-probe")
    try Data("1".utf8).write(to: probe)
    guard
      FileManager.default.fileExists(
        atPath: TestScratch.caseDir.appendingPathComponent("CI-PROBE").path)
    else {
      throw XCTSkip("case-sensitive ファイルシステムでは再現しない")
    }

    // VERSIONS/ 不一致 -> unsafeManagedPath（読出・uninstall とも拒否）
    let verRoot = try freshRoot("case-versions")
    try Support.seedManagedBinary(in: verRoot.url, seed: .init(kind: .claude))
    try caseOnlyRename(
      in: verRoot.url.appendingPathComponent("claude"), from: "versions", to: "VERSIONS")
    assertLookupUnsafe(for: .claude, in: verRoot, label: "VERSIONS/")
    XCTAssertThrowsError(
      try HarnessEngineTestSupport.awaitMain {
        try await HarnessAdapterPersistence.uninstall(
          kind: .claude, in: verRoot, isKindInUse: { _ in false })
      }
    ) { err in
      guard case .unsafeManagedPath = err as? HarnessAdapterError else {
        return XCTFail("VERSIONS/ uninstall は unsafeManagedPath を期待, got \(err)")
      }
    }

    // CLAUDE/ 不一致 -> unsafeManagedPath
    let kindRoot = try freshRoot("case-kind")
    try Support.seedManagedBinary(in: kindRoot.url, seed: .init(kind: .claude))
    try caseOnlyRename(in: kindRoot.url, from: "claude", to: "CLAUDE")
    assertLookupUnsafe(for: .claude, in: kindRoot, label: "CLAUDE/")

    // 本番経路の HARNESS/ と ADAPTERS/ 表記不一致 -> unsafeManagedPath
    try assertProductionRootCaseMismatch(harnessName: "HARNESS", adaptersName: "adapters")
    try assertProductionRootCaseMismatch(harnessName: "harness", adaptersName: "ADAPTERS")

    // Current.json 不一致 -> corruptManagedAdapter、install 修復後にオンディスク名が current.json へ正規化
    try assertCurrentPointerCaseRepair()

    // versionsFD DirectoryID 保護: 実名が VERSIONS でも同一 inode のディレクトリは誤削除しない
    try assertVersionsFDDirectoryIDProtection()
  }

  private func assertProductionRootCaseMismatch(harnessName: String, adaptersName: String) throws {
    let state = TestScratch.caseDir.appendingPathComponent(
      "prod-\(harnessName)-\(adaptersName)", isDirectory: true)
    let actual = state.appendingPathComponent("\(harnessName)/\(adaptersName)", isDirectory: true)
    try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: true)
    let root = HarnessAdapterPersistence.RootLocation(
      url: state.appendingPathComponent("harness/adapters", isDirectory: true),
      checkParentHarnessDir: true)
    assertLookupUnsafe(for: .claude, in: root, label: "\(harnessName)/\(adaptersName)")
  }

  @MainActor
  private func assertCurrentPointerCaseRepair() throws {
    let root = try freshRoot("case-current")
    try Support.seedManagedBinary(in: root.url, seed: .init(kind: .claude, version: "1.0.0"))
    let kindDir = root.url.appendingPathComponent("claude", isDirectory: true)
    try caseOnlyRename(in: kindDir, from: "current.json", to: "Current.json")
    assertLookupCorrupt(for: .claude, in: root, label: "Current.json")

    let zip = HarnessTestZipBuilder.build([
      .file("bin/adapter", content: Data("#!/bin/sh\nexit 0\n".utf8), mode: 0o755)
    ])
    let entry = Support.makeBinaryEntry(
      kind: .claude, version: "1.0.0", sha256: Support.sha256Hex(zip))
    let manager = HarnessAdapterManager(
      adaptersFolder: { root.url },
      transport: StubHarnessAdapterHTTPTransport(download: { _, dest, _, _ in
        try zip.write(to: dest)
        return Int64(zip.count)
      }))
    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(entry) }

    let kindFD = Darwin.open(kindDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(kindFD, 0)
    defer { Darwin.close(kindFD) }
    let names = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD)
    XCTAssertTrue(names.contains { $0.utf8.elementsEqual("current.json".utf8) }, "\(names)")
    XCTAssertFalse(names.contains { $0.utf8.elementsEqual("Current.json".utf8) }, "\(names)")
    guard case .installed = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: root)
    else {
      return XCTFail("修復後は正規 current.json として .installed になるべき")
    }
  }

  private func assertVersionsFDDirectoryIDProtection() throws {
    let root = try freshRoot("versions-id-guard")
    let kindDir = root.url.appendingPathComponent("claude", isDirectory: true)
    let stagingDir = root.url.appendingPathComponent(".staging", isDirectory: true)
    let upperVersions = kindDir.appendingPathComponent("VERSIONS", isDirectory: true)
    let strayDir = kindDir.appendingPathComponent("stray-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: upperVersions, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: strayDir, withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: upperVersions.appendingPathComponent("keep.txt"))

    let kindFD = Darwin.open(kindDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    let verFD = Darwin.open(upperVersions.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    let stagingFD = Darwin.open(stagingDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    defer {
      Darwin.close(kindFD)
      Darwin.close(verFD)
      Darwin.close(stagingFD)
    }
    HarnessAdapterPersistence.cleanupUnexpectedKindEntriesBestEffort(
      kindFD: kindFD, versionsFD: verFD, stagingFD: stagingFD, kind: .claude)

    XCTAssertTrue(
      FileManager.default.fileExists(atPath: upperVersions.appendingPathComponent("keep.txt").path),
      "versionsFD と同一 DirectoryID のディレクトリは誤削除されない")
    XCTAssertFalse(FileManager.default.fileExists(atPath: strayDir.path))
  }

  private func caseOnlyRename(in parent: URL, from oldName: String, to newName: String) throws {
    let tmp = parent.appendingPathComponent("tmp-\(UUID().uuidString)")
    try FileManager.default.moveItem(at: parent.appendingPathComponent(oldName), to: tmp)
    try FileManager.default.moveItem(at: tmp, to: parent.appendingPathComponent(newName))
  }
}
