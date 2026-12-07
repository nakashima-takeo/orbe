import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessTarGzExtractor` の ustar / oldgnu / PAX (`x`・`g`) / GNU (`L`・`K`) / 連結 gzip 展開、
/// 危険エントリ拒否、圧縮爆弾・終端検証、遅延 symlink 作成と境界検証を守る。
///
/// 壊れると何が起きるか: 次期 `.tar.gz` 配布アダプタが展開不能になる、ハードリンクや特殊ファイル・
/// 祖先衝突・未検証 symlink がすり抜けて展開先外へ影響する、または破損 gzip で途中 symlink が残る。
final class HarnessTarGzExtractorTests: OrbeTestCase {
  private typealias Tar = HarnessAdapterTarGzBuilder

  /// ustar (`prefix/name`) / oldgnu / PAX `x`（未知キー・非 UTF-8 値無視、`./` 直前消費）/
  /// PAX `g`（継承と空値解除）/ GNU `L`・`K` / base-256 / `0o7755` 権限剥離 / 重複ディレクトリ /
  /// 連結 gzip / 終端ゼロパディング / `nil → 確定` 進捗遷移を正しく処理する。
  func testExtractsUstarOldGnuPAXGNULongConcatGzipAndStripsSpecialBits() throws {
    let longName = "deep/" + String(repeating: "a", count: 110) + ".txt"
    let longLinkTarget = String(repeating: "a", count: 110) + ".txt"
    let part1 = Tar.buildTar(
      [
        Tar.paxHeader(records: [Tar.paxRecord(key: "path", value: "./")]),
        Tar.directory("./"),
        Tar.directory("dup/"),
        Tar.directory("dup/"),
        Tar.file("tool", content: Data("ustar".utf8), mode: 0o7755, prefix: "usr/local"),
        Tar.file("old.txt", content: Data("gnu".utf8), mode: 0o640, format: .oldGnu),
        Tar.paxHeader(records: [
          Tar.paxRecord(key: "path", value: "pax/override.txt"),
          Tar.paxRecord(key: "size", value: "5"),
          Tar.paxRawRecord(key: "LIBARCHIVE.xattr.user", value: Data([0xFF, 0xFE, 0x00])),
        ]),
        Tar.entry(.init(name: "ignored", sizeOverride: 0, payload: Data("hello".utf8))),
        Tar.paxHeader(isGlobal: true, records: [Tar.paxRecord(key: "path", value: "g/one.txt")]),
        Tar.file("fallback-ignored", content: Data("g1".utf8)),
        Tar.paxHeader(isGlobal: true, records: [Tar.paxRecord(key: "path", value: "")]),
        Tar.file("g/two.txt", content: Data("g2".utf8)),
      ], trailingZeroBlocks: 0)
    let part2 = Tar.buildTar(
      [
        Tar.gnuLongHeader(bytes: Data((longName + "\0").utf8)),
        Tar.file("short", content: Data("long-body".utf8)),
        Tar.gnuLongHeader(isLink: true, bytes: Data((longLinkTarget + "\0").utf8)),
        Tar.symlink("deep/link", target: "short"),
        Tar.entry(.init(name: "b256.bin", useBase256Size: true, payload: Data("base256".utf8))),
      ], trailingZeroBlocks: 2, extraTrailing: Data(repeating: 0, count: 4096))

    let archiveData = Tar.gzip(part1) + Tar.gzip(part2)
    let progressLog = LockedBox<[(Int, Int?)]>([])
    let dest = try extractToFreshDir(archiveData, name: "ok") { done, total in
      progressLog.mutate { $0.append((done, total)) }
    }
    try assertNormalExtractionResults(
      in: dest, longName: longName, longLinkTarget: longLinkTarget, events: progressLog.get())
  }

  private func assertNormalExtractionResults(
    in dest: URL, longName: String, longLinkTarget: String, events: [(Int, Int?)]
  ) throws {
    var toolStat = stat()
    XCTAssertEqual(lstat(dest.appendingPathComponent("usr/local/tool").path, &toolStat), 0)
    XCTAssertEqual(toolStat.st_mode & 0o7777, 0o755, "setuid/setgid/sticky は除去される")
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("old.txt")), Data("gnu".utf8))
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("pax/override.txt")), Data("hello".utf8))
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("g/one.txt")), Data("g1".utf8))
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("g/two.txt")), Data("g2".utf8))
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent(longName)), Data("long-body".utf8))
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: dest.appendingPathComponent("deep/link").path),
      longLinkTarget)
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("b256.bin")), Data("base256".utf8))

    XCTAssertEqual(events.first?.0, 0)
    XCTAssertNil(events.first?.1, "展開中は total == nil")
    XCTAssertTrue(events.dropLast().allSatisfy { $0.1 == nil })
    let last = try XCTUnwrap(events.last)
    XCTAssertGreaterThan(last.0, 0)
    XCTAssertEqual(last.1, last.0, "完了時は確定総数を通知")
  }

  /// ハードリンク・特殊ファイル・ヘッダ不正・パス脱出（結合文字含む）・双方向祖先衝突・
  /// EOF 欠損・各種上限超過を拒否する。
  func testRejectsHardlinksSpecialFilesConflictsAndBadTarHeaders() throws {
    try assertAllRejected(
      tarTypeAndHeaderCases() + tarConflictAndLimitCases(), prefix: "hdr")
  }

  /// 不正な PAX / GNU 拡張ヘッダおよび破損・切り詰め・ゴミ連結・爆弾 gzip を `.invalidArchive` で拒否する。
  func testRejectsInvalidExtendedHeadersAndGzipStreams() throws {
    try assertAllRejected(extendedHeaderFailureCases() + gzipFailureCases(), prefix: "gz")

    // 非通常ファイル（symlink）入力も拒否
    let realArchive = TestScratch.caseDir.appendingPathComponent("real.tar.gz")
    try Tar.buildTarGz([Tar.file("a", content: Data("1".utf8))]).write(to: realArchive)
    let linkArchive = TestScratch.caseDir.appendingPathComponent("link.tar.gz")
    try FileManager.default.createSymbolicLink(at: linkArchive, withDestinationURL: realArchive)
    let dest = TestScratch.caseDir.appendingPathComponent("out-link-in", isDirectory: true)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    XCTAssertThrowsError(try HarnessTarGzExtractor.extract(archiveURL: linkArchive, to: dest)) {
      guard case .ioFailure = $0 as? HarnessAdapterError else {
        return XCTFail("symlink アーカイブ open(O_NOFOLLOW) は ioFailure を期待: \($0)")
      }
    }
  }

  /// symlink は tar EOF と gzip 終端検証の完了まで作成されず、正常 EOF 後も危険・循環 symlink を拒否する。
  func testDefersSymlinkCreationUntilEOFAndRejectsUnsafeSymlinks() throws {
    // 1 ゼロブロックのみの壊れた EOF: 前半の symlink が作成されないことを直接確認する。
    let truncatedEOF = Tar.buildTarGz(
      [
        Tar.file("target.txt", content: Data("ok".utf8)), Tar.symlink("link", target: "target.txt"),
      ],
      trailingZeroBlocks: 1)
    let destTrunc = try expectFailure(
      .init(label: "defer-eof", data: truncatedEOF), name: "defer-eof")
    var st = stat()
    XCTAssertNotEqual(
      lstat(destTrunc.appendingPathComponent("link").path, &st), 0,
      "EOF 未確定の段階では symlink を作成してはならない")

    // gzip CRC 破損でも同様に symlink 未作成
    var badCRC = Tar.buildTarGz([
      Tar.file("target.txt", content: Data("ok".utf8)),
      Tar.symlink("link", target: "target.txt"),
    ])
    badCRC[badCRC.count - 6] ^= 0xFF
    let destCRC = try expectFailure(.init(label: "defer-crc", data: badCRC), name: "defer-crc")
    XCTAssertNotEqual(lstat(destCRC.appendingPathComponent("link").path, &st), 0)

    let unsafeLinks: [TarCase] = [
      .init(label: "ぶら下がり", data: Tar.buildTarGz([Tar.symlink("d", target: "missing")])),
      .init(
        label: "中間 symlink 経由 .. 脱出",
        data: Tar.buildTarGz([
          Tar.directory("r/"), Tar.directory("d1/d2/"),
          Tar.symlink("d1/d2/to_r", target: "../../r"),
          Tar.symlink("d1/d2/esc", target: "to_r/../../outside"),
        ])),
      .init(
        label: "自己祖先循環",
        data: Tar.buildTarGz([Tar.directory("a/b/"), Tar.symlink("a/b/self", target: "..")])),
      .init(
        label: "相互循環",
        data: Tar.buildTarGz([
          Tar.directory("a/"), Tar.directory("b/"),
          Tar.symlink("a/to_b", target: "../b"), Tar.symlink("b/to_a", target: "../a"),
        ])),
      .init(
        label: "ホップ上限超過",
        data: Tar.buildTarGz([
          Tar.file("real", content: Data("x".utf8)),
          Tar.symlink("l1", target: "real"), Tar.symlink("l2", target: "l1"),
          Tar.symlink("l3", target: "l2"),
        ]),
        limits: .init(maxSymlinkHops: 2)),
    ]
    try assertAllRejected(unsafeLinks, prefix: "tsym")
  }
}

private extension HarnessTarGzExtractorTests {
  enum ExpectedError {
    case invalidArchive
    case invalidRelativePath

    func matches(_ error: Error) -> Bool {
      guard let adapter = error as? HarnessAdapterError else { return false }
      switch (self, adapter) {
      case (.invalidArchive, .invalidArchive), (.invalidRelativePath, .invalidRelativePath):
        return true
      default:
        return false
      }
    }
  }

  struct TarCase {
    let label: String
    let data: Data
    var limits: HarnessArchiveLimits = .default
    var expected: ExpectedError = .invalidArchive
  }

  func tarTypeAndHeaderCases() -> [TarCase] {
    [
      .init(
        label: "ハードリンク",
        data: Tar.buildTarGz([
          Tar.file("a", content: Data("1".utf8)), Tar.hardlink("b", target: "a"),
        ])),
      .init(label: "文字デバイス", data: Tar.buildTarGz([Tar.entry(.init(name: "dc", typeflag: 0x33))])),
      .init(label: "FIFO", data: Tar.buildTarGz([Tar.entry(.init(name: "p", typeflag: 0x36))])),
      .init(
        label: "未知 typeflag", data: Tar.buildTarGz([Tar.entry(.init(name: "u", typeflag: 0x39))])),
      .init(
        label: "チェックサム不正", data: Tar.buildTarGz([Tar.entry(.init(name: "a", checksumOverride: 9))])),
      .init(
        label: "不正 magic",
        data: Tar.buildTarGz([
          Tar.entry(.init(name: "a", format: .customMagic(Array("bad!! ".utf8), [0x30, 0x30])))
        ])),
      .init(label: "末尾 / size>0", data: Tar.buildTarGz([Tar.file("d/", content: Data("x".utf8))])),
      .init(
        label: "親脱出 ../", data: Tar.buildTarGz([Tar.file("../evil", content: Data("x".utf8))]),
        expected: .invalidRelativePath),
      .init(
        label: "結合文字 ../",
        data: Tar.buildTarGz([Tar.file("../\u{0301}pwn", content: Data("x".utf8))]),
        expected: .invalidRelativePath),
      .init(
        label: "1 ゼロ EOF",
        data: Tar.buildTarGz([Tar.file("a", content: Data("1".utf8))], trailingZeroBlocks: 1)),
      .init(
        label: "512B 非倍数",
        data: Tar.gzip(Tar.file("a", content: Data("1".utf8)) + Data(repeating: 0, count: 100))),
    ]
  }

  func tarConflictAndLimitCases() -> [TarCase] {
    [
      .init(
        label: "APFS 大小文字重複",
        data: Tar.buildTarGz([
          Tar.file("Dir/a", content: Data("1".utf8)), Tar.file("dir/A", content: Data("2".utf8)),
        ])),
      .init(
        label: "親先出し symlink 祖先衝突",
        data: Tar.buildTarGz([
          Tar.directory("real/"), Tar.symlink("sub", target: "real"),
          Tar.file("sub/pwn", content: Data()),
        ])),
      .init(
        label: "子先出し symlink 祖先衝突",
        data: Tar.buildTarGz([
          Tar.directory("real/"), Tar.file("sub/a", content: Data()),
          Tar.symlink("sub", target: "real"),
        ])),
      .init(
        label: "子先出し file 祖先衝突",
        data: Tar.buildTarGz([
          Tar.file("sub/a", content: Data()), Tar.file("sub", content: Data("x".utf8)),
        ])),
      .init(
        label: "エントリ数上限超過",
        data: Tar.buildTarGz([
          Tar.file("a", content: Data()), Tar.file("b", content: Data()),
        ]),
        limits: .init(maxEntries: 1)),
      .init(
        label: "深さ上限超過",
        data: Tar.buildTarGz([Tar.file("a/b/c", content: Data())]),
        limits: .init(maxPathDepth: 2), expected: .invalidRelativePath),
      .init(
        label: "単体サイズ上限超過",
        data: Tar.buildTarGz([Tar.file("big", content: Data(repeating: 0x41, count: 100))]),
        limits: .init(maxEntryUncompressedBytes: 64)),
      .init(
        label: "合算サイズ上限超過（file + symlink）",
        data: Tar.buildTarGz([
          Tar.file("target.txt", content: Data(repeating: 0x41, count: 12)),
          Tar.symlink("link", target: "target.txt"),
        ]),
        limits: .init(maxTotalUncompressedBytes: 16)),
      .init(
        label: "symlink 長上限超過",
        data: Tar.buildTarGz([
          Tar.file("target.txt", content: Data()), Tar.symlink("link", target: "target.txt"),
        ]),
        limits: .init(maxSymlinkTargetBytes: 4)),
    ]
  }

  func extendedHeaderFailureCases() -> [TarCase] {
    [
      .init(
        label: "PAX x 連続重複",
        data: Tar.buildTarGz([
          Tar.paxHeader(records: [Tar.paxRecord(key: "path", value: "a")]),
          Tar.paxHeader(records: [Tar.paxRecord(key: "path", value: "b")]),
          Tar.file("c", content: Data()),
        ])),
      .init(
        label: "GNU L 連続重複",
        data: Tar.buildTarGz([
          Tar.gnuLongHeader(bytes: Data("a\0".utf8)),
          Tar.gnuLongHeader(bytes: Data("b\0".utf8)),
          Tar.file("c", content: Data()),
        ])),
      .init(
        label: "未消費 PAX x 残存 EOF",
        data: Tar.buildTarGz([Tar.paxHeader(records: [Tar.paxRecord(key: "path", value: "a")])])),
      .init(
        label: "x 保留中の g 割り込み",
        data: Tar.buildTarGz([
          Tar.paxHeader(records: [Tar.paxRecord(key: "path", value: "a")]),
          Tar.paxHeader(isGlobal: true, records: [Tar.paxRecord(key: "path", value: "b")]),
          Tar.file("c", content: Data()),
        ])),
      .init(
        label: "PAX x の空 path",
        data: Tar.buildTarGz([
          Tar.paxHeader(records: [Tar.paxRecord(key: "path", value: "")]),
          Tar.file("c", content: Data()),
        ])),
      .init(
        label: "PAX 長さ先頭ゼロ",
        data: Tar.buildTarGz([
          Tar.paxHeader(records: [Data("011 path=a\n".utf8)]),
          Tar.file("c", content: Data()),
        ])),
      .init(
        label: "GNU L 内部 NUL",
        data: Tar.buildTarGz([
          Tar.gnuLongHeader(bytes: Data("a\0b\0".utf8)),
          Tar.file("c", content: Data()),
        ])),
    ]
  }

  func gzipFailureCases() -> [TarCase] {
    let valid = Tar.buildTarGz([Tar.file("a", content: Data("hello".utf8))])
    var badISIZE = valid
    badISIZE[badISIZE.count - 1] ^= 0x01
    // 未知 PAX g (60 KiB × 75 ≒ 4.5 MiB) で header/entry/PAX 上限内から GzipReader.maxRawBytes を超過させる。
    let padRec = Tar.paxRecord(key: "comment", value: String(repeating: "z", count: 60 * 1024))
    let paxBlock = Tar.paxHeader(isGlobal: true, records: [padRec])
    let bombTar = Tar.buildTar(Array(repeating: paxBlock, count: 75))
    return [
      .init(label: "0 バイト gzip", data: Data()),
      .init(label: "ISIZE 不一致", data: badISIZE),
      .init(label: "gzip 途中切り詰め", data: Data(valid.dropLast(5))),
      .init(label: "連結末尾非 gzip ゴミ", data: valid + Data([0x00, 0x01, 0x02])),
      .init(label: "連結末尾 1B 切り詰め", data: valid + Data([0x1F])),
      .init(
        label: "EOF 後非ゼロバイト",
        data: Tar.buildTarGz(
          [Tar.file("a", content: Data("1".utf8))], trailingZeroBlocks: 2,
          extraTrailing: Data([0x00, 0x01]))),
      .init(
        label: "EOF 後終端ゼロ 1MiB 超過",
        data: Tar.buildTarGz(
          [Tar.file("a", content: Data("1".utf8))], trailingZeroBlocks: 2,
          extraTrailing: Data(repeating: 0, count: 1024 * 1024 + 1))),
      .init(
        label: "生 tar 圧縮爆弾上限超過", data: Tar.gzip(bombTar),
        limits: .init(maxEntries: 10, maxTotalUncompressedBytes: 1024)),
    ]
  }

  func assertAllRejected(
    _ cases: [TarCase], prefix: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    for (index, item) in cases.enumerated() {
      _ = try expectFailure(item, name: "\(prefix)-\(index)", file: file, line: line)
    }
  }

  func expectFailure(
    _ item: TarCase, name: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent("\(name).tar.gz")
    let dest = TestScratch.caseDir.appendingPathComponent("out-\(name)", isDirectory: true)
    try item.data.write(to: url)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    XCTAssertThrowsError(
      try HarnessTarGzExtractor.extract(archiveURL: url, to: dest, limits: item.limits),
      item.label, file: file, line: line
    ) { error in
      XCTAssertTrue(
        item.expected.matches(error), "\(item.label): 予期しないエラー \(error)",
        file: file, line: line)
    }
    return dest
  }

  func extractToFreshDir(
    _ data: Data, name: String, onProgress: (@Sendable (Int, Int?) -> Void)? = nil
  ) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent("\(name).tar.gz")
    let dest = TestScratch.caseDir.appendingPathComponent("out-\(name)", isDirectory: true)
    try data.write(to: url)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    try HarnessTarGzExtractor.extract(archiveURL: url, to: dest, onProgress: onProgress)
    return dest
  }
}
