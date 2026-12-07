import CryptoKit
import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessFileConfinement` の逐次 FD 相対解決（`RESOLVE_BENEATH` 相当）・`readConfinedFile`・
/// スキルマニフェスト SHA-256 のセキュリティ境界と決定論性を守る。
///
/// 壊れると何が起きるか: リポジトリ内の `.orbe/` symlink から `.env` や worktree 外のファイルが
/// 読み込まれる、symlink bomb や相互ディレクトリ循環で走査が停止しない、または付属ファイル・
/// 実行権限の改変が SHA-256 信頼判定をすり抜ける。
final class HarnessFileConfinementTests: OrbeTestCase {
  /// 絶対 symlink・単純 `..` 脱出・兄弟ディレクトリ symlink 経由の事前畳み込み回避を拒否し、
  /// 境界内の正当な相対 symlink は受理する。
  func testConfinementBlocksAbsoluteParentAndSiblingSymlinkEscapes() throws {
    let root = TestScratch.caseDir.appendingPathComponent("confine", isDirectory: true)
    let boundary = root.appendingPathComponent("boundary", isDirectory: true)
    let sub = boundary.appendingPathComponent("a/b", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let secret = root.appendingPathComponent("secret.txt")
    try Data("top-secret".utf8).write(to: secret)
    try Data("safe-body".utf8).write(to: boundary.appendingPathComponent("safe.md"))

    try link(at: boundary.appendingPathComponent("abs.md"), to: secret.path)
    try link(at: boundary.appendingPathComponent("parent.md"), to: "../secret.txt")
    // 事前字句畳み込みだと `a/to_root/../secret.txt` が `a/secret.txt` に見えるが、
    // 実体は `to_root -> ..` で boundary ルートへ戻った後の `..` のため境界外へ脱出する。
    try link(at: boundary.appendingPathComponent("a/to_root"), to: "..")
    try link(at: boundary.appendingPathComponent("via-sibling.md"), to: "a/to_root/../secret.txt")
    try link(at: boundary.appendingPathComponent("ok.md"), to: "a/b/../../safe.md")

    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "abs.md"),
      .symlinkEscape)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "parent.md"),
      .symlinkEscape)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "via-sibling.md"),
      .symlinkEscape)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "/etc/hosts"),
      .symlinkEscape)

    let ok = try HarnessFileConfinement.readConfinedFile(
      boundaryPath: boundary.path, relativePath: "ok.md")
    XCTAssertEqual(ok.data, Data("safe-body".utf8))
    let expectedHex = SHA256.hash(data: ok.data).map { String(format: "%02x", $0) }.joined()
    XCTAssertEqual(ok.digestSHA256, expectedHex)
  }

  /// 通常ファイル末尾 `/`・ディレクトリ・壊れ symlink・FIFO・別ケース（APFS）・`maxBytes` 超過を拒否する。
  func testReadConfinedFileEnforcesTypeCaseAndSizeBoundaries() throws {
    let boundary = TestScratch.caseDir.appendingPathComponent("types", isDirectory: true)
    let dir = boundary.appendingPathComponent("subdir", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("12345".utf8).write(to: boundary.appendingPathComponent("CLAUDE.md"))
    try link(at: boundary.appendingPathComponent("broken.md"), to: "missing.md")
    XCTAssertEqual(mkfifo(boundary.appendingPathComponent("pipe.md").path, 0o600), 0)

    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "CLAUDE.md/"),
      .notADirectory)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "subdir"),
      .notARegularFile)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "broken.md"),
      .brokenSymlink)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "pipe.md"),
      .unsupportedFileType)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "claude.md", exactCase: true),
      .notFound)

    let exact = try HarnessFileConfinement.readConfinedFile(
      boundaryPath: boundary.path, relativePath: "CLAUDE.md", maxBytes: 5)
    XCTAssertEqual(exact.data.count, 5)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "CLAUDE.md", maxBytes: 4),
      .fileTooLarge)
  }

  /// symlink 解決ホップ数（40 成功 / 41 拒否）と展開総成分数上限（symlink bomb 1,024 超過）を遮断する。
  func testConfinementEnforcesHopAndExpandedComponentLimits() throws {
    let boundary = TestScratch.caseDir.appendingPathComponent("limits", isDirectory: true)
    try FileManager.default.createDirectory(at: boundary, withIntermediateDirectories: true)
    try Data("end".utf8).write(to: boundary.appendingPathComponent("h0"))

    for step in 1...41 {
      try link(at: boundary.appendingPathComponent("h\(step)"), to: "h\(step - 1)")
    }
    let atLimit = try HarnessFileConfinement.readConfinedFile(
      boundaryPath: boundary.path, relativePath: "h40")
    XCTAssertEqual(atLimit.data, Data("end".utf8))
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "h41"),
      .symlinkLoop)

    // 1 ホップあたり約 400 個の `./` を展開させ、40 ホップ未満で 1,024 成分上限を超過させる。
    let dots = Array(repeating: ".", count: 350).joined(separator: "/")
    try link(at: boundary.appendingPathComponent("b1"), to: "\(dots)/h0")
    try link(at: boundary.appendingPathComponent("b2"), to: "\(dots)/b1")
    try link(at: boundary.appendingPathComponent("b3"), to: "\(dots)/b2")
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "b3"),
      .symlinkLoop)
  }

  /// `/` 直後の結合文字（`U+0301`・`U+FE0F`）があっても `RESOLVE_BENEATH` 境界から脱出できない。
  func testConfinementRejectsCombiningMarkSlashEscape() throws {
    let root = TestScratch.caseDir.appendingPathComponent("comb-escape", isDirectory: true)
    let boundary = root.appendingPathComponent("roles", isDirectory: true)
    let accentOutside = root.appendingPathComponent("\u{0301}", isDirectory: true)
    let vsOutside = root.appendingPathComponent("\u{FE0F}", isDirectory: true)
    try FileManager.default.createDirectory(at: boundary, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: accentOutside, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: vsOutside, withIntermediateDirectories: true)
    try Data("leaked".utf8).write(to: accentOutside.appendingPathComponent("secret.md"))
    try Data("leaked-vs".utf8).write(to: vsOutside.appendingPathComponent("secret.md"))

    try link(at: boundary.appendingPathComponent("escape.md"), to: "../\u{0301}/secret.md")
    try link(at: boundary.appendingPathComponent("escape-vs.md"), to: "../\u{FE0F}/secret.md")
    try link(at: boundary.appendingPathComponent("out_dir"), to: root.path)
    try link(at: boundary.appendingPathComponent("mid.md"), to: "out_dir/\u{0301}/secret.md")

    let rolesFd = open(boundary.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(rolesFd, 0)
    defer { close(rolesFd) }

    assertFailure(
      try HarnessFileConfinement.readRepositoryRole(rolesDirFd: rolesFd, fileName: "escape.md"),
      .symlinkEscape)
    assertFailure(
      try HarnessFileConfinement.readRepositoryRole(
        rolesDirFd: rolesFd, fileName: "escape-vs.md"),
      .symlinkEscape)
    assertFailure(
      try HarnessFileConfinement.readRepositoryRole(rolesDirFd: rolesFd, fileName: "mid.md"),
      .symlinkEscape)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "/\u{0301}nonexistent", exactCase: false),
      .symlinkEscape)
  }

  func link(at url: URL, to destination: String) throws {
    try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
  }

  func assertFailure<T>(
    _ expression: @autoclosure () throws -> T,
    _ expected: HarnessFileConfinement.Failure,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    do {
      _ = try expression()
      XCTFail("期待した失敗 \(expected) が発生しなかった", file: file, line: line)
    } catch let failure as HarnessFileConfinement.Failure {
      XCTAssertEqual(failure, expected, file: file, line: line)
    } catch {
      XCTFail("想定外のエラー: \(error)", file: file, line: line)
    }
  }

  func readSkill(in skillsDir: URL, name: String) throws -> HarnessFileConfinement.SkillReadResult {
    let fd = open(skillsDir.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    defer { close(fd) }
    return try HarnessFileConfinement.readRepositorySkill(skillsDirFd: fd, directoryName: name)
  }

  func openDirFd(_ url: URL) -> Int32 {
    let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    return fd
  }
}
