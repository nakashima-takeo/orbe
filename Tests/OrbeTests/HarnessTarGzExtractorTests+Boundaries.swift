import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `.tar.gz` の PAX スパース拒否・Trie 総ノード数上限・UTF-8 BOM 非剥離を守る。
extension HarnessTarGzExtractorTests {
  func assertNormalExtractionResults(
    in dest: URL, longName: String, longLinkTarget: String, events: [(Int, Int?)]
  ) throws {
    var dupStat = stat()
    XCTAssertEqual(lstat(dest.appendingPathComponent("dup").path, &dupStat), 0)
    XCTAssertEqual(dupStat.st_mode & S_IFMT, S_IFDIR)
    var toolStat = stat()
    XCTAssertEqual(lstat(dest.appendingPathComponent("usr/local/tool").path, &toolStat), 0)
    XCTAssertEqual(toolStat.st_mode & 0o7777, 0o755, "setuid/setgid/sticky は除去される")
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("old.txt")), Data("gnu".utf8))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: dest.appendingPathComponent("ignored-prefix/old.txt").path),
      "oldGnu は prefix を解釈しない")
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("pax/override.txt")), Data("hello".utf8))
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("g/one.txt")), Data("g1".utf8))
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("g/two.txt")), Data("g2".utf8))
    XCTAssertEqual(try linkDest(dest, "g/link1"), "one.txt")
    XCTAssertEqual(try linkDest(dest, "g/link2"), "one.txt")
    XCTAssertEqual(try linkDest(dest, "g/link3"), "two.txt")
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent(longName)), Data("long-body".utf8))
    XCTAssertEqual(try linkDest(dest, "deep/link"), longLinkTarget)
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("b256.bin")), Data("base256".utf8))

    XCTAssertEqual(events.first?.0, 0)
    XCTAssertNil(events.first?.1, "展開中は total == nil")
    XCTAssertTrue(events.dropLast().allSatisfy { $0.1 == nil })
    let last = try XCTUnwrap(events.last)
    XCTAssertEqual(last.0, 12, "重複 dup/ を二重計上しない厳密件数")
    XCTAssertEqual(last.1, 12, "完了時は確定総数を通知")
  }

  func linkDest(_ root: URL, _ relative: String) throws -> String {
    try FileManager.default.destinationOfSymbolicLink(
      atPath: root.appendingPathComponent(relative).path)
  }

  /// PAX `x` / `g` の `GNU.sparse` および `GNU.sparse.*` スパース指定を `.invalidArchive` で拒否する。
  func testRejectsPAXGNUSparseHeaders() throws {
    let tar = HarnessAdapterTarGzBuilder.self
    let cases: [(String, Data)] = [
      (
        "PAX x GNU.sparse",
        tar.buildTarGz([
          tar.paxHeader(records: [tar.paxRecord(key: "GNU.sparse", value: "1")]),
          tar.file("a", content: Data("x".utf8)),
        ])
      ),
      (
        "PAX x GNU.sparse.major",
        tar.buildTarGz([
          tar.paxHeader(records: [tar.paxRecord(key: "GNU.sparse.major", value: "1")]),
          tar.file("a", content: Data("x".utf8)),
        ])
      ),
      (
        "PAX g GNU.sparse",
        tar.buildTarGz([
          tar.paxHeader(isGlobal: true, records: [tar.paxRecord(key: "GNU.sparse", value: "1")]),
          tar.file("a", content: Data("x".utf8)),
        ])
      ),
      (
        "PAX g GNU.sparse.name",
        tar.buildTarGz([
          tar.paxHeader(
            isGlobal: true, records: [tar.paxRecord(key: "GNU.sparse.name", value: "real")]),
          tar.file("a", content: Data("x".utf8)),
        ])
      ),
    ]
    for (idx, item) in cases.enumerated() {
      let url = TestScratch.caseDir.appendingPathComponent("sparse-\(idx).tar.gz")
      let dest = TestScratch.caseDir.appendingPathComponent("out-sparse-\(idx)", isDirectory: true)
      try item.1.write(to: url)
      try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
      XCTAssertThrowsError(
        try HarnessTarGzExtractor.extract(archiveURL: url, to: dest), item.0
      ) { err in
        guard case .invalidArchive = err as? HarnessAdapterError else {
          return XCTFail("\(item.0): invalidArchive を期待, got \(err)")
        }
      }
    }
  }

  /// `maxEntries: 1` では `a/b`（2 ノード）を受理し、`maxTotalNodes: 1` では `.invalidArchive` で拒否する。
  func testTarGzEnforcesMaxTotalNodesAndAllowsNestedSingleEntry() throws {
    let data = HarnessAdapterTarGzBuilder.buildTarGz([
      HarnessAdapterTarGzBuilder.file("a/b", content: Data("ok".utf8))
    ])
    let url = TestScratch.caseDir.appendingPathComponent("tar-nodes.tar.gz")
    try data.write(to: url)

    let okDest = TestScratch.caseDir.appendingPathComponent("out-tar-nodes-ok", isDirectory: true)
    try FileManager.default.createDirectory(at: okDest, withIntermediateDirectories: true)
    try HarnessTarGzExtractor.extract(
      archiveURL: url, to: okDest, limits: HarnessArchiveLimits(maxEntries: 1))
    XCTAssertEqual(try Data(contentsOf: okDest.appendingPathComponent("a/b")), Data("ok".utf8))

    let badDest = TestScratch.caseDir.appendingPathComponent("out-tar-nodes-bad", isDirectory: true)
    try FileManager.default.createDirectory(at: badDest, withIntermediateDirectories: true)
    XCTAssertThrowsError(
      try HarnessTarGzExtractor.extract(
        archiveURL: url, to: badDest,
        limits: HarnessArchiveLimits(maxEntries: 1, maxTotalNodes: 1))
    ) { err in
      guard case .invalidArchive = err as? HarnessAdapterError else {
        return XCTFail("expected invalidArchive, got \(err)")
      }
    }
  }

  /// ustar・PAX・GNU 拡張ヘッダの先頭 UTF-8 BOM（`0xEF 0xBB 0xBF`）が剥離されず展開される。
  func testTarGzPreservesLeadingUTF8BOMAcrossUstarPAXAndGNUHeaders() throws {
    let tar = HarnessAdapterTarGzBuilder.self
    let ustarName = "\u{FEFF}ustar.txt"
    let paxName = "\u{FEFF}pax.txt"
    let gnuName = "\u{FEFF}gnu.txt"
    let data = tar.buildTarGz([
      tar.file(ustarName, content: Data("u".utf8)),
      tar.paxHeader(records: [tar.paxRecord(key: "path", value: paxName)]),
      tar.file("ignored", content: Data("p".utf8)),
      tar.gnuLongHeader(bytes: Data((gnuName + "\0").utf8)),
      tar.file("short", content: Data("g".utf8)),
      tar.gnuLongHeader(isLink: true, bytes: Data((gnuName + "\0").utf8)),
      tar.symlink("gnu-link", target: "short"),
      tar.paxHeader(records: [tar.paxRecord(key: "linkpath", value: paxName)]),
      tar.symlink("pax-link", target: "ignored"),
    ])
    let url = TestScratch.caseDir.appendingPathComponent("tar-bom.tar.gz")
    let dest = TestScratch.caseDir.appendingPathComponent("out-tar-bom", isDirectory: true)
    try data.write(to: url)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    try HarnessTarGzExtractor.extract(archiveURL: url, to: dest)

    let destFD = Darwin.open(dest.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(destFD, 0)
    defer { Darwin.close(destFD) }
    XCTAssertEqual(
      Set(try HarnessAdapterPathValidator.listDirectoryNames(dirFD: destFD)),
      [ustarName, paxName, gnuName, "gnu-link", "pax-link"])
    XCTAssertEqual(readlinkBytes(dirFD: destFD, name: "gnu-link"), Array(gnuName.utf8))
    XCTAssertEqual(readlinkBytes(dirFD: destFD, name: "pax-link"), Array(paxName.utf8))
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
}
