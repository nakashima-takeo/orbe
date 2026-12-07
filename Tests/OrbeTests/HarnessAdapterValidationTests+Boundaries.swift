import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// URL 資格情報剥離の曖昧・不可視文字・非標準区切り境界、大量ディレクトリ列挙、
/// `currentFD` 解決の `..` 後退・総ステップ上限・キャンセル、UTF-8 BOM 非剥離を守る。
extension HarnessAdapterValidationTests {
  /// スキーム相対・不可視文字挿入・曖昧な `?`/`#`/`@`・パスワード内 `/`・非標準区切りを
  /// fail-closed で剥離し、正当なポート付き URL・IPv6 は保持、BOM 等の書式文字は除去する。
  func testRedactForErrorHandlesAmbiguousAtInvisibleCharsNonStandardSlashesAndBOM() {
    let longSecret = String(repeating: "p", count: 250)
    let cases: [(input: String, expected: String)] = [
      // スキーム相対・先頭空白および不可視文字・制御文字・Bidi 除去
      ("//user:pass@host.example/a.zip", "//host.example/a.zip"),
      ("  //user:pass@host.example/a.zip", "//host.example/a.zip"),
      ("\u{00A0}//user:secret@host/a.zip", "//host/a.zip"),
      ("\u{3000}//user:secret@host/a.zip", "//host/a.zip"),
      ("\u{007F}//user:secret@host/a.zip", "//host/a.zip"),
      ("\u{202E}//user:secret@host/a.zip", "//host/a.zip"),
      ("https:\u{0000}//user:secret@host/a.zip", "https://host/a.zip"),
      ("https:\t//user:secret@host/a.zip", "https://host/a.zip"),
      ("/\r\n/user:secret@host/a.zip", "//host/a.zip"),
      ("\u{202E}https://user:\(longSecret)@host/a.zip", "https://host/a.zip"),
      // パス無し URL のクエリ／フラグメント内 @（曖昧ケース全剥離・ホスト偽装防止）
      ("https://cdn.example.com?email=a@b.com&sig=TOPSECRET", "https://"),
      ("http://cdn.example.com?email=alice@example.com&sig=SECRET&next=/home", "http://"),
      ("http://cdn.example.com#section@SECRET", "http://"),
      ("//cdn.example.com?email=a@b&token=SECRET", "//"),
      ("https://user:pw@cdn.example.com?sig=a@SECRET", "https://"),
      ("http://evil.example?x=@cdn.agentclientprotocol.com", "http://"),
      ("https://user:pw@cdn.example.com?sig=tok", "https://cdn.example.com"),
      // パスワード内 ? / # / /
      ("https://user:p?w@host.example/a.zip", "https://"),
      ("https://user:p#w@host.example/a.zip", "https://"),
      ("https://user:s3cr/3t@host.example/a.zip", "https://"),
      ("https://user:s3cr3t?a/b@host.example/a.zip", "https://"),
      // バックスラッシュ・スラッシュ数異常・スキームのみ・authority のみ
      ("https:\\\\user:secret@host/a.zip", "https:\\\\host/a.zip"),
      ("\\\\user:secret@host/a.zip", "\\\\host/a.zip"),
      ("https:/\\user:secret@host/a.zip", "https:/\\host/a.zip"),
      ("https:///user:secret@host/a.zip", "https:///host/a.zip"),
      ("https:/user:secret@host/a.zip", "https:/host/a.zip"),
      ("https:user:pw@host", "host"),
      ("https:user:pw@host/a.zip", "host/a.zip"),
      ("user:secret@host/a.zip", "host/a.zip"),
      // 正当なポート付き URL・IPv6 は保持し、BOM 等の Unicode 書式文字は除去
      ("https://host:8443/users/@alice", "https://host:8443/users/@alice"),
      ("https://[2001:db8::1]:8443/users/@alice?k=v", "https://[2001:db8::1]:8443/users/@alice"),
      ("https://\u{FEFF}host.example/a.zip", "https://host.example/a.zip"),
    ]
    for item in cases {
      XCTAssertEqual(
        HarnessAdapterURLPolicy.redactForError(item.input), item.expected, item.input)
    }
  }

  /// `DIR.__dd_buf`（8,192B）を複数回跨ぐ大量エントリでも欠損・範囲外読込なく列挙でき、
  /// 同一 FD の再列挙（`rewinddir`）でも全件一致する。
  func testListDirectoryNamesEnumeratesAcrossReaddirBufferAndRewinds() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("many-entries", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dirFD = Darwin.open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(dirFD, 0)
    defer { Darwin.close(dirFD) }

    var expected: Set<String> = []
    for idx in 0..<400 {
      let name = String(format: "entry-%04d-%@", idx, String(repeating: "x", count: 32))
      expected.insert(name)
      let fd = openat(dirFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      XCTAssertGreaterThanOrEqual(fd, 0)
      Darwin.close(fd)
    }

    let first = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: dirFD)
    let second = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: dirFD)
    XCTAssertEqual(first.count, expected.count)
    XCTAssertEqual(Set(first), expected)
    XCTAssertEqual(Set(second), expected)
  }

  /// `currentFD` 解決が `..` 後退を含む正当な symlink を受理し、総ステップ上限超過を
  /// `.resolutionLimitExceeded` で遮断し、キャンセル済み `Task` で `CancellationError` を送出する。
  func testSymlinkResolutionHandlesParentTraversalStepLimitAndCancellation() throws {
    let root = TestScratch.caseDir.appendingPathComponent("sym-steps", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("r/sub"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("d1/d2"), withIntermediateDirectories: true)
    try Data("ok".utf8).write(to: root.appendingPathComponent("r/sub/target.txt"))
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("d1/d2/to_r").path, withDestinationPath: "../../r")
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("d1/d2/via_parent").path,
      withDestinationPath: "to_r/sub/../sub/target.txt")

    // 2 本の symlink の総解決ステップ: to_r(6) + via_parent(11) = 17 ステップ
    try HarnessAdapterPathValidator.validateSymlinks(under: root, maxTotalResolutionSteps: 17)
    let rootFD = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(rootFD, 0)
    defer { Darwin.close(rootFD) }
    let realRoot = try XCTUnwrap(HarnessAdapterPathValidator.canonicalPath(ofFD: rootFD))
    let resolved = try HarnessAdapterPathValidator.resolveContainedRegularFile(
      components: ["d1", "d2", "via_parent"], rootFD: rootFD, realRoot: realRoot)
    XCTAssertTrue(resolved.realPath.hasSuffix("/r/sub/target.txt"), resolved.realPath)

    XCTAssertThrowsError(
      try HarnessAdapterPathValidator.validateSymlinks(under: root, maxTotalResolutionSteps: 16)
    ) { err in
      XCTAssertEqual(
        err as? HarnessAdapterPathValidator.PathResolutionError,
        .resolutionLimitExceeded(16))
    }

    let gate = AsyncGate()
    let outcome = LockedBox<Result<Void, Error>?>(nil)
    let task = Task {
      _ = await gate.wait(resumeOnCancel: true)
      do {
        var remaining = 100
        var st = stat()
        XCTAssertEqual(fstat(rootFD, &st), 0)
        _ = try HarnessAdapterPathValidator.resolveComponentByComponent(
          ["d1", "d2", "via_parent"],
          rootFD: rootFD,
          rootID: .init(st),
          limits: .init(maxHops: 16, maxTargetBytes: 1_024, maxTotalSteps: 100),
          remainingSteps: &remaining)
        outcome.set(.success(()))
      } catch {
        outcome.set(.failure(error))
      }
    }
    pumpMain(until: { gate.hasEntered }, "解決タスク起動待ち")
    task.cancel()
    pumpMain(until: { outcome.get() != nil }, "キャンセル後の即中断待ち")
    if case .failure(let error) = outcome.get() {
      XCTAssertTrue(error is CancellationError, "CancellationError を期待: \(error)")
    } else {
      XCTFail("事前キャンセル済み Task は中断すべき")
    }
  }

  /// 先頭 UTF-8 BOM（`0xEF 0xBB 0xBF`）付きファイル名・symlink 先・パス要素が剥離されない。
  func testPathAndSymlinkValidationPreservesLeadingUTF8BOM() throws {
    let bom = "\u{FEFF}"
    let bomFile = "\(bom)target.txt"
    let bomDir = "\(bom)dir"
    XCTAssertEqual(
      try HarnessAdapterPathValidator.normalizeRelativePath(
        "\(bomDir)/\(bomFile)/", allowDirectoryMarker: true),
      [bomDir, bomFile])

    let root = TestScratch.caseDir.appendingPathComponent("bom-root", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(bomDir), withIntermediateDirectories: true)
    try Data("bom".utf8).write(to: root.appendingPathComponent("\(bomDir)/\(bomFile)"))
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("\(bomDir)/link").path, withDestinationPath: bomFile)

    let dirFD = Darwin.open(
      root.appendingPathComponent(bomDir).path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(dirFD, 0)
    defer { Darwin.close(dirFD) }
    let names = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: dirFD)
    XCTAssertEqual(Set(names), [bomFile, "link"])
    XCTAssertTrue(names.contains { $0.utf8.starts(with: [0xEF, 0xBB, 0xBF]) })

    try HarnessAdapterPathValidator.validateSymlinks(under: root)
    let rootFD = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(rootFD, 0)
    defer { Darwin.close(rootFD) }
    let realRoot = try XCTUnwrap(HarnessAdapterPathValidator.canonicalPath(ofFD: rootFD))
    let resolved = try HarnessAdapterPathValidator.resolveContainedRegularFile(
      components: [bomDir, "link"], rootFD: rootFD, realRoot: realRoot)
    XCTAssertTrue(resolved.realPath.hasSuffix("/\(bomDir)/\(bomFile)"), resolved.realPath)
  }
}
