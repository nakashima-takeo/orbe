import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessArchivePathTable` Trie 衝突/ノード上限、ZIP 圧縮サイズ重畳拒否、
/// Pass 2 完了後の Pass 3 偽装 DEFLATE 拒否、UTF-8 BOM 非剥離を守る。
extension HarnessZipExtractorTests {
  func assertPass3SpoofedSymlinkAfterPass2(
    validReg: HarnessTestZipBuilder.Item,
    spoofedSym: HarnessTestZipBuilder.Item
  ) throws {
    let limits = HarnessArchiveLimits(maxTotalUncompressedBytes: 16)
    let zipData = HarnessTestZipBuilder.build([validReg, spoofedSym])
    let zipURL = TestScratch.caseDir.appendingPathComponent("p23-pass3-spoof.zip")
    let dest = TestScratch.caseDir.appendingPathComponent("out-p23-pass3-spoof", isDirectory: true)
    try zipData.write(to: zipURL)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

    let fd = Darwin.open(zipURL.path, O_RDONLY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(fd, 0)
    defer { Darwin.close(fd) }
    XCTAssertNoThrow(try HarnessZipArchive.parse(fd: fd, limits: limits))

    XCTAssertThrowsError(
      try HarnessZipExtractor.extract(archiveURL: zipURL, to: dest, limits: limits)
    ) { err in
      guard case .invalidArchive = err as? HarnessAdapterError else {
        return XCTFail("expected invalidArchive, got \(err)")
      }
    }
    var st = stat()
    XCTAssertEqual(
      lstat(dest.appendingPathComponent("target.txt").path, &st), 0,
      "Pass 2 の通常ファイル展開後に Pass 3 の偽装 symlink で失敗する")
    XCTAssertNotEqual(lstat(dest.appendingPathComponent("link").path, &st), 0)
  }

  /// Trie 衝突表が双方向祖先衝突・大小文字重複・重複ディレクトリスキップ・暗黙親昇格・
  /// `maxTotalNodes` 上限（および `maxEntries: 1` の `a/b` 契約）を守る。
  func testPathTableTrieEnforcesConflictsPromotionAndMaxTotalNodes() throws {
    var table = HarnessArchivePathTable(maxTotalNodes: 6)
    XCTAssertFalse(try table.register(components: [], kind: .directory))
    XCTAssertTrue(try table.register(components: ["a", "b"], kind: .regularFile))
    XCTAssertEqual(table.totalNodes, 2)
    XCTAssertTrue(
      try table.register(components: ["A"], kind: .directory), "暗黙親から明示ディレクトリへの昇格は true")
    XCTAssertEqual(table.totalNodes, 2, "昇格ではノード数が増えない")
    XCTAssertFalse(try table.register(components: ["a"], kind: .directory), "重複ディレクトリは false")

    assertInvalidArchive(try table.register(components: ["a", "B"], kind: .regularFile), "大小文字重複")
    assertInvalidArchive(
      try table.register(components: ["a", "b", "c"], kind: .regularFile), "親先出し file 衝突")
    assertInvalidArchive(try table.register(components: ["a"], kind: .symlink), "子先出し symlink 衝突")
    XCTAssertTrue(try table.register(components: ["sub", "x"], kind: .regularFile))
    assertInvalidArchive(
      try table.register(components: ["sub"], kind: .regularFile), "暗黙親への file 衝突")
    XCTAssertTrue(try table.register(components: ["lnk"], kind: .symlink))
    assertInvalidArchive(
      try table.register(components: ["lnk", "child"], kind: .regularFile), "親先出し symlink 衝突")

    var capped = HarnessArchivePathTable(maxTotalNodes: 3)
    XCTAssertTrue(try capped.register(components: ["p", "q", "r"], kind: .regularFile))
    XCTAssertEqual(capped.totalNodes, 3)
    assertInvalidArchive(try capped.register(components: ["s"], kind: .regularFile), "総ノード上限超過")

    // maxEntries: 1 の既定 maxTotalNodes は 4 のため、a/b（2 ノード）が受理される。
    let singleNested = HarnessTestZipBuilder.build([
      .file("a/b", content: Data("ok".utf8))
    ])
    let okURL = TestScratch.caseDir.appendingPathComponent("nested-ok.zip")
    let okDest = TestScratch.caseDir.appendingPathComponent("out-nested-ok", isDirectory: true)
    try singleNested.write(to: okURL)
    try FileManager.default.createDirectory(at: okDest, withIntermediateDirectories: true)
    try HarnessZipExtractor.extract(
      archiveURL: okURL, to: okDest, limits: HarnessArchiveLimits(maxEntries: 1))
    XCTAssertEqual(try Data(contentsOf: okDest.appendingPathComponent("a/b")), Data("ok".utf8))

    let overDest = TestScratch.caseDir.appendingPathComponent("out-nested-over", isDirectory: true)
    try FileManager.default.createDirectory(at: overDest, withIntermediateDirectories: true)
    assertInvalidArchive(
      try HarnessZipExtractor.extract(
        archiveURL: okURL, to: overDest,
        limits: HarnessArchiveLimits(maxEntries: 1, maxTotalNodes: 1)),
      "ZIP maxTotalNodes 超過")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: overDest.path), [])
  }

  /// Central Directory の圧縮サイズ合計が `directory.offset` を超える重畳 ZIP を Pass 1 で拒否する。
  func testRejectsOverlappingZipCompressedSizesExceedingCentralDirectoryOffset() throws {
    let payload = Data(repeating: 0x41, count: 100)
    let first = HarnessTestZipBuilder.Item.file("a.txt", content: payload)
    var overlap = HarnessTestZipBuilder.Item.file("b.txt", content: payload)
    overlap.localHeaderOffsetOverride = 0
    overlap.omitLocalRecord = true
    let data = HarnessTestZipBuilder.build([first, overlap])

    let zipURL = TestScratch.caseDir.appendingPathComponent("overlap.zip")
    let dest = TestScratch.caseDir.appendingPathComponent("out-overlap", isDirectory: true)
    try data.write(to: zipURL)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

    let fd = Darwin.open(zipURL.path, O_RDONLY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(fd, 0)
    defer { Darwin.close(fd) }
    assertInvalidArchive(try HarnessZipArchive.parse(fd: fd, limits: .default), "重畳 ZIP Pass 1")
    assertInvalidArchive(
      try HarnessZipExtractor.extract(archiveURL: zipURL, to: dest), "重畳 ZIP extract")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [])
  }

  /// ZIP のエントリ名および symlink 先の先頭 UTF-8 BOM（`0xEF 0xBB 0xBF`）が剥離されない。
  func testZipPreservesLeadingUTF8BOMInEntryNamesAndSymlinkTargets() throws {
    let bomTarget = "\u{FEFF}bom.txt"
    let bomLink = "\u{FEFF}link"
    let data = HarnessTestZipBuilder.build([
      .file(bomTarget, content: Data("bom-zip".utf8)),
      .symlink(bomLink, target: bomTarget),
    ])
    let zipURL = TestScratch.caseDir.appendingPathComponent("bom.zip")
    let dest = TestScratch.caseDir.appendingPathComponent("out-bom", isDirectory: true)
    try data.write(to: zipURL)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    try HarnessZipExtractor.extract(archiveURL: zipURL, to: dest)

    let destFD = Darwin.open(dest.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(destFD, 0)
    defer { Darwin.close(destFD) }
    XCTAssertEqual(
      Set(try HarnessAdapterPathValidator.listDirectoryNames(dirFD: destFD)),
      [bomTarget, bomLink])
    let rawTarget = readlinkBytes(dirFD: destFD, name: bomLink)
    XCTAssertEqual(rawTarget, Array(bomTarget.utf8))
    XCTAssertTrue(rawTarget.starts(with: [0xEF, 0xBB, 0xBF]))
  }

  private func readlinkBytes(dirFD: Int32, name: String) -> [UInt8] {
    var buf = [UInt8](repeating: 0, count: 256)
    let len = buf.withUnsafeMutableBytes { raw -> Int in
      guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return -1 }
      return readlinkat(dirFD, name, base, raw.count)
    }
    XCTAssertGreaterThan(len, 0)
    return Array(buf[0..<max(0, len)])
  }

  private func assertInvalidArchive(
    _ expression: @autoclosure () throws -> Any,
    _ label: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertThrowsError(try expression(), label, file: file, line: line) { err in
      guard case .invalidArchive = err as? HarnessAdapterError else {
        return XCTFail("\(label): invalidArchive を期待, got \(err)", file: file, line: line)
      }
    }
  }
}
