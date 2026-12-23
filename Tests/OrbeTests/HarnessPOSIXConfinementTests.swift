import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス層全体で共用する下位 POSIX 閉じ込めプリミティブ（`HarnessPOSIXConfinement`）の
/// `FD_CLOEXEC`・`F_GETPATH`・独立 open file description 列挙・`HarnessPOSIXFileID` 契約を守る。
///
/// 壊れると何が起きるか: 子プロセスへディレクトリや書込中ファイル FD が継承されたり、
/// ディレクトリ列挙が元 FD の `f_offset` を汚染したり、実体パス検証が欠落する。
final class HarnessPOSIXConfinementTests: OrbeTestCase {
  /// `dupCloexec` が `FD_CLOEXEC` 付きで同一ファイルを指す独立 FD 番号を返し、無効 FD は `-1` を返す。
  func testDupCloexecSetsCloseOnExecFlagAndPreservesFileIdentity() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("dup-cloexec", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let rawFD = Darwin.open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(rawFD, 0)
    defer { Darwin.close(rawFD) }

    let duplicated = HarnessPOSIXConfinement.dupCloexec(rawFD)
    XCTAssertGreaterThanOrEqual(duplicated, 0)
    defer { Darwin.close(duplicated) }

    let flags = fcntl(duplicated, F_GETFD)
    XCTAssertNotEqual(flags, -1)
    XCTAssertNotEqual(flags & FD_CLOEXEC, 0, "dupCloexec の戻り FD には FD_CLOEXEC が必須")

    var rawStat = stat()
    var dupStat = stat()
    XCTAssertEqual(fstat(rawFD, &rawStat), 0)
    XCTAssertEqual(fstat(duplicated, &dupStat), 0)
    XCTAssertEqual(HarnessPOSIXFileID(rawStat), HarnessPOSIXFileID(dupStat))

    XCTAssertEqual(HarnessPOSIXConfinement.dupCloexec(-1), -1)
    XCTAssertNil(HarnessPOSIXConfinement.resolvedPath(forFD: -1))
  }

  /// `listDirectoryNames` は独立 open file description（`openat(".")`）で列挙するため、
  /// 元 FD 側の `readdir` 位置（`f_offset`）を一切進めない・巻き戻さない。
  func testListDirectoryNamesDoesNotPerturbCallerFileOffset() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("independent-offset", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var expected: Set<String> = []
    let seedFD = Darwin.open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(seedFD, 0)
    defer { Darwin.close(seedFD) }
    // DIR.__dd_buf（8,192B）を複数回跨ぐ規模で作成し、5 件読出時点で f_offset が EOF に達しないようにする。
    for idx in 0..<400 {
      let name = String(format: "entry-%04d-%@", idx, String(repeating: "x", count: 32))
      expected.insert(name)
      let fd = openat(seedFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      XCTAssertGreaterThanOrEqual(fd, 0)
      Darwin.close(fd)
    }

    let rawFD = Darwin.open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(rawFD, 0)
    let streamFD = HarnessPOSIXConfinement.dupCloexec(rawFD)
    XCTAssertGreaterThanOrEqual(streamFD, 0)
    guard let dirStream = fdopendir(streamFD) else {
      Darwin.close(streamFD)
      Darwin.close(rawFD)
      return XCTFail("fdopendir に失敗")
    }
    defer {
      closedir(dirStream)
      Darwin.close(rawFD)
    }

    var seenFromStream: [String] = []
    while seenFromStream.count < 5,
      let bytes = try HarnessPOSIXConfinement.nextDirectoryEntryBytes(dirStream)
    {
      if HarnessPOSIXConfinement.isDotOrDotDot(bytes) { continue }
      seenFromStream.append(try XCTUnwrap(String(validating: bytes, as: UTF8.self)))
    }
    XCTAssertEqual(seenFromStream.count, 5)

    // 独立 open file description で列挙しても元 FD 共有ストリームの位置は変わらない。
    let listed = try HarnessPOSIXConfinement.listDirectoryNames(dirFD: rawFD)
    XCTAssertEqual(listed.sorted(), expected.sorted(), "重複も欠落も無く列挙する")

    while let bytes = try HarnessPOSIXConfinement.nextDirectoryEntryBytes(dirStream) {
      if HarnessPOSIXConfinement.isDotOrDotDot(bytes) { continue }
      seenFromStream.append(try XCTUnwrap(String(validating: bytes, as: UTF8.self)))
    }
    XCTAssertEqual(seenFromStream.count, expected.count, "f_offset 破壊により重複・欠落が起きない")
    XCTAssertEqual(Set(seenFromStream), expected)
  }

  /// アダプタ管理・展開系の公開 FD 取得経路（`openAdaptersRoot`・`openRelativeDirectory`・`openOrCreateDirectoryChain`）
  /// が返す FD すべてに `FD_CLOEXEC` が付与されている。
  func testAdapterConfinementReturnedFDsHaveCloseOnExecFlag() throws {
    let rootURL = TestScratch.caseDir.appendingPathComponent("adapters-cloexec", isDirectory: true)
    let root = HarnessAdapterPersistence.RootLocation(url: rootURL, checkParentHarnessDir: false)
    let rootFD = try XCTUnwrap(
      try HarnessAdapterPersistence.openAdaptersRoot(root, createIfMissing: true))
    defer { Darwin.close(rootFD) }
    assertCloseOnExec(rootFD, label: "openAdaptersRoot")

    let chainFD = try HarnessArchiveExtractor.openOrCreateDirectoryChain(
      rootFD: rootFD, components: ["a", "b"][...])
    defer { Darwin.close(chainFD) }
    assertCloseOnExec(chainFD, label: "openOrCreateDirectoryChain")

    let relFD = try HarnessAdapterPathValidator.openRelativeDirectory(
      rootFD: rootFD, components: ["a", "b"][...])
    defer { Darwin.close(relFD) }
    assertCloseOnExec(relFD, label: "openRelativeDirectory")

    let emptyRelFD = try HarnessAdapterPathValidator.openRelativeDirectory(
      rootFD: rootFD, components: [][...])
    defer { Darwin.close(emptyRelFD) }
    assertCloseOnExec(emptyRelFD, label: "openRelativeDirectory(empty)")

    let resolved = try XCTUnwrap(HarnessPOSIXConfinement.resolvedPath(forFD: relFD))
    XCTAssertTrue(resolved.hasSuffix("/a/b"), resolved)
  }

  private func assertCloseOnExec(_ fd: Int32, label: String) {
    let flags = fcntl(fd, F_GETFD)
    XCTAssertNotEqual(flags, -1, "\(label): F_GETFD 失敗")
    XCTAssertNotEqual(flags & FD_CLOEXEC, 0, "\(label): FD_CLOEXEC が欠落")
  }
}
