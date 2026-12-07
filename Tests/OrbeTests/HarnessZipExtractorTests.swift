import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessZipArchive` / `HarnessZipExtractor` の 3 パス検証・FD 相対展開・ZIP64・
/// 共通ペイロード検証・シンボリックリンク境界および循環検査を守る。
///
/// 壊れると何が起きるか: zip-slip や symlink 経由書込で展開先外のファイルを上書きする、
/// zip-bomb でディスクを使い切る、循環 symlink で後続走査や削除が無限ループに陥る、
/// または正当なバンドル内相対リンク・ZIP64・DOS ZIP が展開不能になる。
final class HarnessZipExtractorTests: OrbeTestCase {
  private typealias Zip = HarnessTestZipBuilder
  private typealias Item = HarnessTestZipBuilder.Item

  /// STORE / raw DEFLATE / ZIP64 / bit 3 data descriptor / `./` ルート印 / Prepend 末尾 `/` /
  /// `setuid+setgid+sticky` 剥ぎ / 正当な相対 symlink / DOS Host OS の POSIX モード非解釈を守る。
  func testExtractsStoreDeflateZip64RelativeSymlinkAndStripsSpecialBits() throws {
    var ddItem = Item.file("data/desc.txt", content: Data("descriptor-body".utf8), deflate: true)
    ddItem.flags = 0x0008

    var dosItem = Item.file("dos.txt", content: Data("dos-body".utf8))
    dosItem.hostOS = 0
    // DOS Host OS では上位 16 bit に S_IFLNK 相当のゴミが入っていても通常ファイル 0o644 として扱う。
    dosItem.posixMode = UInt16(S_IFLNK) | 0o777

    var zip64Item = Item.file(
      "bin/tool", content: Data("#!/bin/sh\necho ok\n".utf8), mode: 0o7755, deflate: true)
    zip64Item.useZip64Extra = true

    let items: [Item] = [
      .directory("./"),
      .directory("a\u{0600}/"),
      .file("plain.txt", content: Data("stored".utf8), mode: 0o640, deflate: false),
      zip64Item, ddItem, dosItem,
      .symlink("bin/tool-link", target: "tool", deflate: true),
    ]
    let dest = try extractToFreshDir(
      Zip.build(items, options: .init(useZip64EOCD: true, comment: Data("ok".utf8))), name: "ok")

    var prependStat = stat()
    XCTAssertEqual(lstat(dest.appendingPathComponent("a\u{0600}").path, &prependStat), 0)
    XCTAssertEqual(prependStat.st_mode & S_IFMT, S_IFDIR, "Prepend 直後の末尾 / もディレクトリ扱い")
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("plain.txt")), Data("stored".utf8))
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("data/desc.txt")),
      Data("descriptor-body".utf8))

    var toolStat = stat()
    XCTAssertEqual(lstat(dest.appendingPathComponent("bin/tool").path, &toolStat), 0)
    XCTAssertEqual(toolStat.st_mode & 0o7777, 0o755, "setuid/setgid/sticky は除去される")

    var dosStat = stat()
    XCTAssertEqual(lstat(dest.appendingPathComponent("dos.txt").path, &dosStat), 0)
    XCTAssertEqual(dosStat.st_mode & S_IFMT, S_IFREG, "DOS Host OS は symlink 誤解釈しない")
    XCTAssertEqual(dosStat.st_mode & 0o777, 0o644)

    let linkTarget = try FileManager.default.destinationOfSymbolicLink(
      atPath: dest.appendingPathComponent("bin/tool-link").path)
    XCTAssertEqual(linkTarget, "tool")
  }

  /// Pass 1 が不正ヘッダ・パス脱出（結合文字迂回含む）・APFS 大小文字衝突・双方向祖先衝突・
  /// 宣言サイズ/件数/深さ上限超過を展開先へ一切書き込まずに拒否する。
  func testRejectsMalformedCentralDirectoryPathTraversalAndCaseCollisions() throws {
    try assertAllRejected(
      pass1HeaderAndPathCases() + pass1ConflictAndLimitCases(),
      options: .init(prefix: "p1", requireEmptyDest: true))
  }

  /// Pass 2（通常ファイル）と Pass 3（symlink）の共通ペイロード検証が
  /// Pass 1 を通過した LFH 改竄・CRC 不一致・宣言サイズ偽装 DEFLATE の zip-bomb を拒否する。
  func testRejectsPayloadTamperingAndZipBombAcrossRegularAndSymlink() throws {
    var badName = Item.file("a.txt", content: Data("hello".utf8))
    badName.lfhNameOverride = Data("b.txt".utf8)
    var badMethod = Item.file("a.txt", content: Data("hello".utf8), deflate: false)
    badMethod.lfhMethodOverride = 8
    var badCRC = Item.file("a.txt", content: Data("hello".utf8), deflate: true)
    badCRC.crcOverride = 0xDEAD_BEEF
    var badSymCRC = Item.symlink("link", target: "a.txt", deflate: true)
    badSymCRC.crcOverride = 0x1234_5678

    // Pass 1 を通過させるため deflate + declaredUncompressedOverride で宣言サイズを小さく偽装する。
    var spoofedSingle = Item.file(
      "bomb", content: Data(repeating: 0x41, count: 4096), deflate: true)
    spoofedSingle.declaredUncompressedOverride = 16
    var spoofedReg = Item.file(
      "target.txt", content: Data(repeating: 0x41, count: 12), deflate: true)
    spoofedReg.declaredUncompressedOverride = 4
    var spoofedSym = Item.symlink("link", target: "target.txt", deflate: true)
    spoofedSym.declaredUncompressedOverride = 4
    var spoofedSymLen = Item.symlink("link", target: "target.txt", deflate: true)
    spoofedSymLen.declaredUncompressedOverride = 4

    let cases: [ZipCase] = [
      .init(label: "LFH ファイル名不一致", data: Zip.build([badName])),
      .init(label: "LFH 圧縮方式不一致", data: Zip.build([badMethod])),
      .init(label: "通常ファイル CRC 不一致", data: Zip.build([badCRC])),
      .init(
        label: "symlink CRC 不一致", data: Zip.build([.file("a.txt", content: Data()), badSymCRC])),
      .init(
        label: "偽装 DEFLATE 単体 zip-bomb", data: Zip.build([spoofedSingle]),
        limits: .init(maxEntryUncompressedBytes: 1024)),
      .init(
        label: "偽装 DEFLATE 合算 zip-bomb", data: Zip.build([spoofedReg, spoofedSym]),
        limits: .init(maxTotalUncompressedBytes: 16)),
      .init(
        label: "偽装 DEFLATE symlink 長超過",
        data: Zip.build([.file("target.txt", content: Data()), spoofedSymLen]),
        limits: .init(maxSymlinkTargetBytes: 4)),
    ]
    try assertAllRejected(cases, options: .init(prefix: "p23", requirePass1Success: true))

    var bigBomb = Item.file(
      "bomb", content: Data(repeating: 0x41, count: 128 * 1024), deflate: true)
    bigBomb.declaredUncompressedOverride = 16
    let (bombURL, bombDest) = try prepareExtraction(Zip.build([bigBomb]), name: "p23-early-stop")
    XCTAssertThrowsError(
      try HarnessZipExtractor.extract(
        archiveURL: bombURL, to: bombDest, limits: .init(maxEntryUncompressedBytes: 1024)))
    var bombStat = stat()
    if lstat(bombDest.appendingPathComponent("bomb").path, &bombStat) == 0 {
      XCTAssertEqual(bombStat.st_size, 0, "上限超過チャンクは書込前に即中断される")
    }
  }

  /// Pass 3 が絶対パス・境界外脱出（中間 symlink 経由 `..` / bounce-back 含む）・ぶら下がり・
  /// ホップ超過・ルート参照・自己/相互ディレクトリ循環を拒否する。
  func testRejectsUnsafeAndCyclicSymlinks() throws {
    let cases: [ZipCase] = [
      .init(label: "絶対パス", data: Zip.build([.symlink("abs", target: "/etc/passwd")])),
      .init(label: "親脱出", data: Zip.build([.symlink("esc", target: "../outside")])),
      .init(label: "ぶら下がり", data: Zip.build([.symlink("dangling", target: "missing.txt")])),
      .init(label: "ルート自身参照", data: Zip.build([.symlink("root", target: ".")])),
      .init(
        label: "中間 symlink 経由 .. 脱出",
        data: Zip.build([
          .directory("r/"), .directory("d1/d2/"),
          .symlink("d1/d2/to_r", target: "../../r"),
          .symlink("d1/d2/esc", target: "to_r/../../outside"),
        ])),
      .init(
        label: "中間 symlink 経由 bounce-back 脱出",
        data: Zip.build([
          .file("r/ok", content: Data("x".utf8)), .directory("d1/d2/"),
          .symlink("d1/d2/to_r", target: "../../r"),
          .symlink("d1/d2/bounce", target: "to_r/../../out-sym-5/r/ok"),
        ])),
      .init(
        label: "中間 symlink 経由ルート参照",
        data: Zip.build([
          .directory("r/"), .directory("d1/"),
          .symlink("d1/to_r", target: "../r"),
          .symlink("d1/to_root", target: "to_r/.."),
        ])),
      .init(
        label: "ホップ上限超過",
        data: Zip.build([
          .file("real", content: Data("x".utf8)),
          .symlink("l1", target: "real"), .symlink("l2", target: "l1"),
          .symlink("l3", target: "l2"),
        ]),
        limits: .init(maxSymlinkHops: 2)),
      .init(
        label: "自己祖先循環（..）",
        data: Zip.build([.directory("a/b/"), .symlink("a/b/self", target: "..")])),
      .init(
        label: "自己ディレクトリ循環（.）",
        data: Zip.build([.directory("a/"), .symlink("a/self", target: ".")])),
      .init(
        label: "相互ディレクトリ循環",
        data: Zip.build([
          .directory("a/"), .directory("b/"),
          .symlink("a/to_b", target: "../b"), .symlink("b/to_a", target: "../a"),
        ])),
    ]
    try assertAllRejected(cases, options: .init(prefix: "sym"))
  }

  /// case-insensitive APFS 上で大小文字違いのディレクトリ symlink による相互・自己循環を拒否する。
  func testRejectsCaseVariantCyclicSymlinksOnCaseInsensitiveAPFS() throws {
    let probeA = TestScratch.caseDir.appendingPathComponent("case-probe")
    let probeB = TestScratch.caseDir.appendingPathComponent("CASE-PROBE")
    try Data("1".utf8).write(to: probeA)
    guard FileManager.default.fileExists(atPath: probeB.path) else {
      throw XCTSkip("case-sensitive ファイルシステムでは再現しない")
    }

    let mutual = Zip.build([
      .directory("a/"), .directory("b/"),
      .symlink("a/to_b", target: "../B"),
      .symlink("b/to_a", target: "../A"),
    ])
    let selfCycle = Zip.build([.directory("a/"), .symlink("a/self", target: "../A")])
    try assertAllRejected(
      [
        .init(label: "大小文字相互循環", data: mutual),
        .init(label: "大小文字自己循環", data: selfCycle),
      ],
      options: .init(prefix: "sym-case"))
  }

  /// 末尾 `/` 付き中間ディレクトリ symlink 経由の通常ファイルは受理し、通常ファイルへの末尾 `/` は拒否する。
  func testAllowsRegularFileThroughTrailingSlashDirectorySymlink() throws {
    let ok = Zip.build([
      .file("realdir/tool", content: Data("ok".utf8), mode: 0o755),
      .symlink("dirlink", target: "realdir/"),
      .symlink("tool-link", target: "dirlink/tool"),
    ])
    let dest = try extractToFreshDir(ok, name: "sym-trailing-slash")
    XCTAssertEqual(
      try Data(contentsOf: dest.appendingPathComponent("tool-link")), Data("ok".utf8))

    try assertAllRejected(
      [
        .init(
          label: "通常ファイルへの末尾 / symlink",
          data: Zip.build([
            .file("realdir/tool", content: Data("ok".utf8)),
            .symlink("bad", target: "realdir/tool/"),
          ])),
        .init(
          label: "チェーン経由の通常ファイル末尾 / symlink",
          data: Zip.build([
            .file("realdir/tool", content: Data("ok".utf8)),
            .symlink("l2", target: "realdir/tool"),
            .symlink("l1", target: "l2/"),
          ])),
      ],
      options: .init(prefix: "sym-trailing-bad"))
  }
}

private extension HarnessZipExtractorTests {
  enum ExpectedZipError {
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

  struct ZipCase {
    let label: String
    let data: Data
    var limits: HarnessArchiveLimits = .default
    var expected: ExpectedZipError = .invalidArchive
  }

  struct RejectionOptions {
    let prefix: String
    var requireEmptyDest = false
    var requirePass1Success = false
  }

  func pass1HeaderAndPathCases() -> [ZipCase] {
    var encrypted = Item.file("a.txt", content: Data("x".utf8))
    encrypted.flags = 0x0001
    var unsupportedMethod = Item.file("a.txt", content: Data("x".utf8))
    unsupportedMethod.method = 12
    var fifo = Item.file("pipe", content: Data())
    fifo.posixMode = UInt16(S_IFIFO) | 0o644
    var nonUTF8 = Item.file("x", content: Data("x".utf8))
    nonUTF8.nameBytes = Data([0xFF, 0xFE])

    return [
      .init(
        label: "マルチディスク",
        data: Zip.build([.file("a", content: Data())], options: .init(diskNumber: 1))),
      .init(label: "暗号化", data: Zip.build([encrypted])),
      .init(label: "未対応圧縮方式", data: Zip.build([unsupportedMethod])),
      .init(label: "FIFO 特殊ファイル", data: Zip.build([fifo])),
      .init(label: "非 UTF-8 パス", data: Zip.build([nonUTF8])),
      .init(
        label: "親脱出 ../", data: Zip.build([.file("../evil", content: Data("x".utf8))]),
        expected: .invalidRelativePath),
      .init(
        label: "結合文字 ../ 迂回",
        data: Zip.build([.file("../\u{0301}pwn", content: Data("x".utf8))]),
        expected: .invalidRelativePath),
      .init(
        label: "絶対パス", data: Zip.build([.file("/etc/evil", content: Data("x".utf8))]),
        expected: .invalidRelativePath),
      .init(
        label: "バックスラッシュ", data: Zip.build([.file("a\\b", content: Data("x".utf8))]),
        expected: .invalidRelativePath),
      .init(
        label: "Windows ドライブ", data: Zip.build([.file("C:foo", content: Data("x".utf8))]),
        expected: .invalidRelativePath),
      .init(
        label: "空の中間要素", data: Zip.build([.file("a//b", content: Data("x".utf8))]),
        expected: .invalidRelativePath),
    ]
  }

  func pass1ConflictAndLimitCases() -> [ZipCase] {
    [
      .init(
        label: "APFS 大小文字重複",
        data: Zip.build([
          .file("Dir/file", content: Data("1".utf8)), .file("dir/FILE", content: Data("2".utf8)),
        ])),
      .init(
        label: "symlink 配下エントリ（親先出し）",
        data: Zip.build([
          .directory("real/"), .symlink("sub", target: "real"), .file("sub/pwn", content: Data()),
        ])),
      .init(
        label: "symlink 祖先衝突（子先出し）",
        data: Zip.build([
          .directory("real/"), .file("sub/a", content: Data()), .symlink("sub", target: "real"),
        ])),
      .init(
        label: "エントリ数上限超過",
        data: Zip.build([.file("a", content: Data()), .file("b", content: Data())]),
        limits: .init(maxEntries: 1)),
      .init(
        label: "深さ上限超過", data: Zip.build([.file("a/b/c", content: Data())]),
        limits: .init(maxPathDepth: 2), expected: .invalidRelativePath),
      .init(
        label: "Pass 1 宣言単体サイズ上限超過",
        data: Zip.build([.file("big", content: Data(repeating: 0x41, count: 4096), deflate: true)]),
        limits: .init(maxEntryUncompressedBytes: 1024)),
      .init(
        label: "Pass 1 宣言合算サイズ上限超過",
        data: Zip.build([
          .file("target.txt", content: Data(repeating: 0x41, count: 12)),
          .symlink("link", target: "target.txt"),
        ]),
        limits: .init(maxTotalUncompressedBytes: 16)),
      .init(
        label: "Pass 1 宣言 symlink 長超過",
        data: Zip.build([
          .file("target.txt", content: Data()), .symlink("link", target: "target.txt"),
        ]),
        limits: .init(maxSymlinkTargetBytes: 4)),
    ]
  }

  func assertAllRejected(
    _ cases: [ZipCase],
    options: RejectionOptions,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    for (index, item) in cases.enumerated() {
      let (zipURL, dest) = try prepareExtraction(item.data, name: "\(options.prefix)-\(index)")
      if options.requirePass1Success {
        let fd = Darwin.open(zipURL.path, O_RDONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd, 0, item.label, file: file, line: line)
        defer { if fd >= 0 { Darwin.close(fd) } }
        XCTAssertNoThrow(
          try HarnessZipArchive.parse(fd: fd, limits: item.limits),
          "\(item.label): Pass 1 を通過してから Pass 2/3 で拒否される必要がある",
          file: file, line: line)
      }
      XCTAssertThrowsError(
        try HarnessZipExtractor.extract(archiveURL: zipURL, to: dest, limits: item.limits),
        item.label, file: file, line: line
      ) { error in
        XCTAssertTrue(
          item.expected.matches(error),
          "\(item.label): 予期しないエラー \(error)", file: file, line: line)
      }
      if options.requireEmptyDest {
        let contents = try FileManager.default.contentsOfDirectory(atPath: dest.path)
        XCTAssertEqual(contents, [], "\(item.label): 展開前に拒否される必要がある", file: file, line: line)
      }
    }
  }

  func prepareExtraction(_ zipData: Data, name: String) throws -> (URL, URL) {
    let zipURL = TestScratch.caseDir.appendingPathComponent("\(name).zip")
    let dest = TestScratch.caseDir.appendingPathComponent("out-\(name)", isDirectory: true)
    try zipData.write(to: zipURL)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    return (zipURL, dest)
  }

  @discardableResult
  func extractToFreshDir(
    _ zipData: Data,
    name: String,
    limits: HarnessArchiveLimits = .default
  ) throws -> URL {
    let (zipURL, dest) = try prepareExtraction(zipData, name: name)
    try HarnessZipExtractor.extract(archiveURL: zipURL, to: dest, limits: limits)
    return dest
  }
}
