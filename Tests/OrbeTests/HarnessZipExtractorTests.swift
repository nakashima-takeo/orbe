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

  /// STORE / raw DEFLATE / ZIP64 / bit 3 data descriptor / `./` ルート印 / `setuid+setgid+sticky` 剥ぎ /
  /// 正当なアーカイブ内相対 symlink / DOS Host OS の POSIX モード非解釈を正しく処理する。
  func testExtractsStoreDeflateZip64RelativeSymlinkAndStripsSpecialBits() throws {
    var ddItem = Item.file("data/desc.txt", content: Data("descriptor-body".utf8), deflate: true)
    ddItem.flags = 0x0008

    var dosItem = Item.file("dos.txt", content: Data("dos-body".utf8))
    dosItem.hostOS = 0
    // DOS Host OS では上位 16 bit に S_IFLNK 相当のゴミが入っていても通常ファイル 0o644 として扱う。
    dosItem.posixMode = UInt16(S_IFLNK) | 0o777

    var zip64Item = Item.file(
      "bin/tool", content: Data("#!/bin/sh\necho ok\n".utf8), mode: 0o6755, deflate: true)
    zip64Item.useZip64Extra = true

    let items: [Item] = [
      .directory("./"),
      .file("plain.txt", content: Data("stored".utf8), mode: 0o640, deflate: false),
      zip64Item,
      ddItem,
      dosItem,
      .symlink("bin/tool-link", target: "tool", deflate: true),
    ]
    let dest = try extractToFreshDir(
      Zip.build(items, options: .init(useZip64EOCD: true, comment: Data("ok".utf8))), name: "ok")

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

  private struct ZipCase {
    let label: String
    let data: Data
    var limits: HarnessZipArchive.Limits = .default
  }

  /// Pass 1 がマルチディスク・暗号化・未対応圧縮・特殊ファイル・非 UTF-8・パス脱出・
  /// 大文字小文字衝突・symlink 配下エントリ・上限超過を展開前に拒否する。
  func testRejectsMalformedCentralDirectoryPathTraversalAndCaseCollisions() throws {
    var encrypted = Item.file("a.txt", content: Data("x".utf8))
    encrypted.flags = 0x0001
    var unsupportedMethod = Item.file("a.txt", content: Data("x".utf8))
    unsupportedMethod.method = 12
    var fifo = Item.file("pipe", content: Data())
    fifo.posixMode = UInt16(S_IFIFO) | 0o644
    var nonUTF8 = Item.file("x", content: Data("x".utf8))
    nonUTF8.nameBytes = Data([0xFF, 0xFE])

    let cases: [ZipCase] = [
      .init(
        label: "マルチディスク",
        data: Zip.build([.file("a", content: Data())], options: .init(diskNumber: 1))),
      .init(label: "暗号化", data: Zip.build([encrypted])),
      .init(label: "未対応圧縮方式", data: Zip.build([unsupportedMethod])),
      .init(label: "FIFO 特殊ファイル", data: Zip.build([fifo])),
      .init(label: "非 UTF-8 パス", data: Zip.build([nonUTF8])),
      .init(label: "親脱出 ../", data: Zip.build([.file("../evil", content: Data("x".utf8))])),
      .init(label: "絶対パス", data: Zip.build([.file("/etc/evil", content: Data("x".utf8))])),
      .init(label: "バックスラッシュ", data: Zip.build([.file("a\\b", content: Data("x".utf8))])),
      .init(label: "Windows ドライブ", data: Zip.build([.file("C:foo", content: Data("x".utf8))])),
      .init(label: "空の中間要素", data: Zip.build([.file("a//b", content: Data("x".utf8))])),
      .init(
        label: "APFS 大小文字重複",
        data: Zip.build([
          .file("Dir/file", content: Data("1".utf8)), .file("dir/FILE", content: Data("2".utf8)),
        ])),
      .init(
        label: "symlink 配下エントリ",
        data: Zip.build([
          .directory("real/"), .symlink("sub", target: "real"), .file("sub/pwn", content: Data()),
        ])),
      .init(
        label: "エントリ数上限超過",
        data: Zip.build([.file("a", content: Data()), .file("b", content: Data())]),
        limits: .init(maxEntries: 1)),
      .init(
        label: "深さ上限超過", data: Zip.build([.file("a/b/c", content: Data())]),
        limits: .init(maxPathDepth: 2)),
    ]
    assertAllRejected(cases, prefix: "p1")
  }

  /// Pass 2（通常ファイル）と Pass 3（symlink）の共通ペイロード検証が
  /// LFH 改竄・CRC 不一致・単体/合算展開サイズ上限超過（zip-bomb）を拒否する。
  func testRejectsPayloadTamperingAndZipBombAcrossRegularAndSymlink() throws {
    var badName = Item.file("a.txt", content: Data("hello".utf8))
    badName.lfhNameOverride = Data("b.txt".utf8)
    var badMethod = Item.file("a.txt", content: Data("hello".utf8), deflate: false)
    badMethod.lfhMethodOverride = 8
    var badCRC = Item.file("a.txt", content: Data("hello".utf8), deflate: true)
    badCRC.crcOverride = 0xDEAD_BEEF
    var badSymCRC = Item.symlink("link", target: "a.txt", deflate: true)
    badSymCRC.crcOverride = 0x1234_5678

    let bomb = Item.file("bomb", content: Data(repeating: 0x41, count: 4096), deflate: true)
    let combinedRegular = Item.file("target.txt", content: Data(repeating: 0x41, count: 12))
    let combinedSymlink = Item.symlink("link", target: "target.txt")

    let cases: [ZipCase] = [
      .init(label: "LFH ファイル名不一致", data: Zip.build([badName])),
      .init(label: "LFH 圧縮方式不一致", data: Zip.build([badMethod])),
      .init(label: "通常ファイル CRC 不一致", data: Zip.build([badCRC])),
      .init(
        label: "symlink CRC 不一致", data: Zip.build([.file("a.txt", content: Data()), badSymCRC])),
      .init(
        label: "単体サイズ上限超過", data: Zip.build([bomb]), limits: .init(maxEntryUncompressedBytes: 1024)),
      .init(
        label: "Pass 2 + Pass 3 合算サイズ上限超過",
        data: Zip.build([combinedRegular, combinedSymlink]),
        limits: .init(maxTotalUncompressedBytes: 16)),
      .init(
        label: "symlink ターゲット長超過",
        data: Zip.build([
          .file("target.txt", content: Data()), .symlink("link", target: "target.txt"),
        ]),
        limits: .init(maxSymlinkTargetBytes: 4)),
    ]
    assertAllRejected(cases, prefix: "p23")
  }

  /// Pass 3 が絶対パス・境界外脱出・ぶら下がり・ホップ超過・ルート参照・自己/相互ディレクトリ循環を拒否する。
  func testRejectsUnsafeAndCyclicSymlinks() throws {
    let cases: [ZipCase] = [
      .init(label: "絶対パス", data: Zip.build([.symlink("abs", target: "/etc/passwd")])),
      .init(label: "親脱出", data: Zip.build([.symlink("esc", target: "../outside")])),
      .init(label: "ぶら下がり", data: Zip.build([.symlink("dangling", target: "missing.txt")])),
      .init(label: "ルート自身参照", data: Zip.build([.symlink("root", target: ".")])),
      .init(
        label: "ホップ上限超過",
        data: Zip.build([
          .file("real", content: Data("x".utf8)),
          .symlink("l1", target: "real"),
          .symlink("l2", target: "l1"),
          .symlink("l3", target: "l2"),
        ]),
        limits: .init(maxSymlinkHops: 2)),
      .init(
        label: "自己祖先循環", data: Zip.build([.directory("a/"), .symlink("a/self", target: "..")])),
      .init(
        label: "相互ディレクトリ循環",
        data: Zip.build([
          .directory("a/"), .directory("b/"),
          .symlink("a/to_b", target: "../b"),
          .symlink("b/to_a", target: "../a"),
        ])),
    ]
    assertAllRejected(cases, prefix: "sym")
  }

  private func assertAllRejected(_ cases: [ZipCase], prefix: String) {
    for (index, item) in cases.enumerated() {
      XCTAssertThrowsError(
        try extractToFreshDir(item.data, name: "\(prefix)-\(index)", limits: item.limits),
        item.label)
    }
  }

  /// case-insensitive APFS 上で大小文字違いのディレクトリ symlink による自己・相互循環も拒否する。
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
    XCTExpectFailure(
      "HarnessAdapterValidation+Symlinks.swift:55 がリンク先表記のまま directoryEdges に登録するため、APFS 大小文字違いの閉路を見逃す"
    ) {
      do {
        _ = try extractToFreshDir(mutual, name: "sym-case-cycle")
        XCTFail("APFS 大小文字違いの相互循環 symlink が通過した")
      } catch {}
    }
  }

  /// 末尾 `/` 付きの中間ディレクトリ symlink（`dirlink -> realdir/`）を経由する通常ファイルを受理する。
  func testAllowsRegularFileThroughTrailingSlashDirectorySymlink() throws {
    let data = Zip.build([
      .file("realdir/tool", content: Data("ok".utf8), mode: 0o755),
      .symlink("dirlink", target: "realdir/"),
      .symlink("tool-link", target: "dirlink/tool"),
    ])
    XCTExpectFailure(
      "HarnessAdapterValidation+Symlinks.swift:187 が pending.isEmpty 未確認で mustBeDirectory を立て誤拒否する"
    ) {
      do {
        let dest = try extractToFreshDir(data, name: "sym-trailing-slash")
        XCTAssertEqual(
          try Data(contentsOf: dest.appendingPathComponent("tool-link")), Data("ok".utf8))
      } catch {
        XCTFail("正当な末尾 / 付き中間ディレクトリ symlink 経由の通常ファイルが拒否された: \(error)")
      }
    }
  }

  @discardableResult
  private func extractToFreshDir(
    _ zipData: Data,
    name: String,
    limits: HarnessZipArchive.Limits = .default
  ) throws -> URL {
    let zipURL = TestScratch.caseDir.appendingPathComponent("\(name).zip")
    let dest = TestScratch.caseDir.appendingPathComponent("out-\(name)", isDirectory: true)
    try zipData.write(to: zipURL)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    try HarnessZipExtractor.extract(archiveURL: zipURL, to: dest, limits: limits)
    return dest
  }
}
