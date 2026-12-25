import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessAdapterPersistenceVerifyTests: OrbeTestCase {
  typealias Support = HarnessAdapterTestSupport
  typealias Mutator = (String, (URL) throws -> Void)

  func testLoadManagedAdapterValidatesCurrentPointerAbsentLayoutAndVersionsKind() throws {
    for (name, mutate) in pointerCorruptionCases() {
      let root = try freshRoot("ptr-\(name)")
      try Support.seedManagedBinary(in: root.url, seed: .init(kind: .claude))
      try mutate(root.url.appendingPathComponent("claude", isDirectory: true))
      assertLookupCorrupt(for: .claude, in: root, label: name)
    }

    let okRoot = try freshRoot("absent-ok")
    try Support.seedManagedBinary(in: okRoot.url, seed: .init(kind: .claude))
    let okKind = okRoot.url.appendingPathComponent("claude", isDirectory: true)
    try FileManager.default.removeItem(at: okKind.appendingPathComponent("current.json"))
    try Data("{}".utf8).write(
      to: okKind.appendingPathComponent(".current-\(UUID().uuidString).tmp"))
    guard
      case .notInstalled = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: okRoot)
    else {
      return XCTFail("versions と正準 .current-<UUID>.tmp のみは .notInstalled を期待")
    }

    for (label, extra) in [
      ("lower-tmp", ".current-\(UUID().uuidString.lowercased()).tmp"),
      ("stray-manifest", "manifest.json"),
    ] {
      let badRoot = try freshRoot("absent-\(label)")
      try Support.seedManagedBinary(in: badRoot.url, seed: .init(kind: .claude))
      let kindDir = badRoot.url.appendingPathComponent("claude", isDirectory: true)
      try FileManager.default.removeItem(at: kindDir.appendingPathComponent("current.json"))
      try Data("x".utf8).write(to: kindDir.appendingPathComponent(extra))
      assertLookupCorrupt(for: .claude, in: badRoot, label: label)
    }

    for isSymlink in [true, false] {
      let root = try freshRoot(isSymlink ? "ver-symlink" : "ver-file")
      let kindDir = root.url.appendingPathComponent("claude", isDirectory: true)
      try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
      let versionsURL = kindDir.appendingPathComponent("versions")
      if isSymlink {
        let ext = TestScratch.caseDir.appendingPathComponent("ext-ver-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ext, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: versionsURL, withDestinationURL: ext)
      } else {
        try Data("not-dir".utf8).write(to: versionsURL)
      }
      assertLookupUnsafe(
        for: .claude, in: root, label: isSymlink ? "versions symlink" : "versions file")
    }
  }

  func testVerifyRejectsManifestAndBinaryCorruptions() throws {
    for (name, mutate) in manifestHeaderCorruptionCases() + binaryFieldCorruptionCases() {
      let root = try freshRoot("bin-\(name)")
      try Support.seedManagedBinary(in: root.url, seed: .init(kind: .claude))
      let genDir = try Support.currentGenerationDir(for: .claude, in: root.url)
      try mutate(genDir)
      assertLookupCorrupt(for: .claude, in: root, label: name)
    }
  }

  func testVerifyRejectsNPXTargetBoundaryAndManifestCorruptions() throws {
    for (name, mutate) in npxManifestCorruptionCases() + npxSymlinkCorruptionCases() {
      let root = try freshRoot("npx-\(name)")
      try Support.seedManagedNPX(
        in: root.url,
        seed: .init(kind: .codex, packageName: "@scope/codex-acp", runtime: .direct, mode: 0o755))
      let genDir = try Support.currentGenerationDir(for: .codex, in: root.url)
      try mutate(genDir)
      assertLookupCorrupt(for: .codex, in: root, label: name)
    }
  }

  func testVerifyPropagatesIOFailureAndRejectsParentHarnessSymlinkOnRead() throws {
    if geteuid() != 0 {
      for target in ["current.json", "manifest.json"] {
        let root = try freshRoot("eacces-\(target)")
        try Support.seedManagedBinary(in: root.url, seed: .init(kind: .claude))
        let fileURL: URL =
          if target == "current.json" {
            root.url.appendingPathComponent("claude/current.json")
          } else {
            try Support.currentGenerationDir(for: .claude, in: root.url)
              .appendingPathComponent("manifest.json")
          }
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o000], ofItemAtPath: fileURL.path)
        defer {
          try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
        let lookup = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: root)
        guard case .corrupt(.ioFailure) = lookup else {
          return XCTFail("\(target) EACCES は .corrupt(.ioFailure) を期待: \(lookup)")
        }
      }
    }

    let stateRoot = TestScratch.caseDir.appendingPathComponent("read-parent", isDirectory: true)
    let realHarness = TestScratch.caseDir.appendingPathComponent(
      "read-real/harness", isDirectory: true)
    try FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: realHarness.appendingPathComponent("adapters"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: stateRoot.appendingPathComponent("harness"), withDestinationURL: realHarness)
    let prodRoot = HarnessAdapterPersistence.RootLocation(
      url: stateRoot.appendingPathComponent("harness/adapters", isDirectory: true),
      checkParentHarnessDir: true)
    assertLookupUnsafe(for: .claude, in: prodRoot, label: "親 harness symlink 読出")

    try Support.seedManagedBinary(
      in: realHarness.appendingPathComponent("adapters"), seed: .init(kind: .claude))
    let diResolver = HarnessAdapterResolver(
      adaptersFolder: { prodRoot.url }, pathProvider: { "/usr/bin:/bin" })
    XCTAssertNoThrow(
      try diResolver.resolveCommand(for: .claude, settings: EffectiveSettings(.init())))
  }

  @MainActor
  func testLoadManagedAdapterRejectsPayloadAnchorMismatchAndAvoidsCorruptDuringConcurrentSwap()
    throws
  {
    let root = try freshRoot("anchor")
    try Support.seedManagedBinary(in: root.url, seed: .init(kind: .claude))
    let genDir = try Support.currentGenerationDir(for: .claude, in: root.url)
    let genFD = Darwin.open(genDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(genFD, 0)
    defer { Darwin.close(genFD) }
    XCTAssertThrowsError(
      try HarnessAdapterPersistence.verifyAdapterDirectory(
        adapterFD: genFD, expectedKind: .claude, expectedRealPayload: "/wrong/expected/payload")
    ) { err in
      guard case .unsafeManagedPath = err as? HarnessAdapterError else {
        return XCTFail("expected unsafeManagedPath, got \(err)")
      }
    }
    try assertConcurrentSwapAvoidsCorrupt()
  }

  @MainActor
  private func assertConcurrentSwapAvoidsCorrupt() throws {
    let raceRoot = try freshRoot("race")
    let zip = HarnessTestZipBuilder.build([
      .file("bin/adapter", content: Data("#!/bin/sh\nexit 0\n".utf8), mode: 0o755)
    ])
    let sha = Support.sha256Hex(zip)
    let manager = Support.makeTestAdapterManager(
      adaptersFolder: { raceRoot.url },
      transport: StubHarnessAdapterHTTPTransport(download: { _, dest, _, _ in
        try zip.write(to: dest)
        return Int64(zip.count)
      }))
    let initial = Support.makeBinaryEntry(kind: .claude, version: "1.0.0", sha256: sha)
    _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(initial) }

    let corruptSeen = LockedBox<String?>(nil)
    let readCount = LockedBox(0)
    let stop = LockedBox(false)
    let group = DispatchGroup()
    for _ in 0..<4 {
      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        defer { group.leave() }
        while !stop.get() {
          let lookup = HarnessAdapterPersistence.loadManagedAdapter(for: .claude, in: raceRoot)
          readCount.mutate { $0 += 1 }
          if case .corrupt(let err) = lookup {
            corruptSeen.mutate { if $0 == nil { $0 = "\(err)" } }
            return
          }
        }
      }
    }
    defer {
      stop.set(true)
      group.wait()
    }
    func awaitReaderProgress(after base: Int, label: String) {
      XCTAssertTrue(
        waitUntil(10) { readCount.get() > base || corruptSeen.get() != nil }, label)
    }
    awaitReaderProgress(after: 0, label: "開始前に最低 1 回読取完了")
    for minor in 1...10 where corruptSeen.get() == nil {
      let next = Support.makeBinaryEntry(kind: .claude, version: "1.\(minor).0", sha256: sha)
      _ = try HarnessEngineTestSupport.awaitMain { try await manager.update(using: next) }
      awaitReaderProgress(after: readCount.get(), label: "update \(minor) 後の読取完了")
    }
    for _ in 0..<15 where corruptSeen.get() == nil {
      _ = try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) }
      _ = try HarnessEngineTestSupport.awaitMain { try await manager.install(initial) }
    }
    if corruptSeen.get() == nil {
      _ = try HarnessEngineTestSupport.awaitMain { try await manager.uninstall(.claude) }
    }
    stop.set(true)
    group.wait()
    XCTAssertGreaterThan(readCount.get(), 15, "並行読取が空振りしていないこと")
    XCTAssertNil(corruptSeen.get(), "並行更新・削除・再導入で .corrupt 誤報が出てはならない")
  }

  func freshRoot(_ name: String) throws -> HarnessAdapterPersistence.RootLocation {
    let url = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return .init(url: url, checkParentHarnessDir: false)
  }

  func assertLookupCorrupt(
    for kind: HarnessAgentKind, in root: HarnessAdapterPersistence.RootLocation, label: String
  ) {
    let result = HarnessAdapterPersistence.loadManagedAdapter(for: kind, in: root)
    guard case .corrupt(.corruptManagedAdapter(kind, _)) = result else {
      return XCTFail("\(label): .corrupt(.corruptManagedAdapter) を期待, got \(result)")
    }
  }

  func assertLookupUnsafe(
    for kind: HarnessAgentKind, in root: HarnessAdapterPersistence.RootLocation, label: String
  ) {
    let result = HarnessAdapterPersistence.loadManagedAdapter(for: kind, in: root)
    guard case .corrupt(.unsafeManagedPath) = result else {
      return XCTFail("\(label): .corrupt(.unsafeManagedPath) を期待, got \(result)")
    }
  }
}
