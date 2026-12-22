import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `GitWorktreeOperationProbe.gitDir` と `GitWorktreeRoot.branch` がファイルを安全に読み込むための境界を守る。
///
/// 壊れると何が起きるか: symlink や FIFO・巨大な `.git` / `HEAD` があると、メインスレッドが詰まるか、
/// 意図しないパスを読み、停止している git 操作の検知やブランチの表示が誤動作する。
extension GitWorktreeOperationTests {
  /// `.git` の symlink・FIFO・8,192 B 超過・NUL・非 UTF-8・非先頭行 `gitdir:`・単独 `\r` を拒否し、
  /// 8,192 B ちょうどと `..` を含む相対／絶対 `gitdir:` は正規化して受理する。
  func testGitDirRejectsUnsafePointersAndAcceptsNormalizedBoundary() throws {
    let base = TestScratch.caseDir.appendingPathComponent("gitdir-safety", isDirectory: true)
    let targetDir = base.appendingPathComponent("real-git", isDirectory: true)
    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

    let symWt = try makeEmptyDir(base.appendingPathComponent("sym"))
    try FileManager.default.createSymbolicLink(
      atPath: symWt.appendingPathComponent(".git").path, withDestinationPath: targetDir.path)
    XCTAssertNil(GitWorktreeOperationProbe.gitDir(worktreeAt: symWt.path), "symlink .git は拒否")

    let fifoWt = try makeEmptyDir(base.appendingPathComponent("fifo"))
    let fifoPath = fifoWt.appendingPathComponent(".git").path
    XCTAssertEqual(mkfifo(fifoPath, 0o600), 0)
    XCTAssertNil(
      GitWorktreeOperationProbe.gitDir(worktreeAt: fifoWt.path),
      "FIFO .git はブロックせず拒否")

    let exactWt = try makeEmptyDir(base.appendingPathComponent("exact"))
    let prefix = "gitdir: \(targetDir.path)\n"
    let exactPadding = String(
      repeating: "a", count: GitWorktreeOperationProbe.maxPointerFileBytes - prefix.utf8.count)
    try Data((prefix + exactPadding).utf8).write(to: exactWt.appendingPathComponent(".git"))
    XCTAssertEqual(
      GitWorktreeOperationProbe.gitDir(worktreeAt: exactWt.path),
      (targetDir.path as NSString).standardizingPath,
      "8,192 B ちょうどは受理")

    let overWt = try makeEmptyDir(base.appendingPathComponent("over"))
    try Data((prefix + exactPadding + "x").utf8).write(to: overWt.appendingPathComponent(".git"))
    XCTAssertNil(GitWorktreeOperationProbe.gitDir(worktreeAt: overWt.path), "8,193 B は拒否")

    try assertRejectedDotGit(base, name: "nul", data: Data("gitdir: /a\0b\n".utf8))
    try assertRejectedDotGit(base, name: "bad-utf8", data: Data([0x67, 0x69, 0x74, 0xFF]))
    try assertRejectedDotGit(base, name: "second-line", data: Data("\ngitdir: /a/b\n".utf8))
    try assertRejectedDotGit(base, name: "comment-first", data: Data("x\ngitdir: /a/b\n".utf8))
    try assertRejectedDotGit(base, name: "bare-cr", data: Data("gitdir: /a\r/b\n".utf8))

    let relWt = try makeEmptyDir(base.appendingPathComponent("rel"))
    try Data("gitdir: ../real-git\r\n".utf8).write(to: relWt.appendingPathComponent(".git"))
    XCTAssertEqual(
      GitWorktreeOperationProbe.gitDir(worktreeAt: relWt.path),
      (targetDir.path as NSString).standardizingPath,
      "1 行 CRLF と相対パスは正規化して解決")
  }

  /// CRLF で複数行ある `.git` は 1 行目のみ解決し、先頭の CRLF 空行と、LF を伴わない末尾の `\r` は拒否する。
  func testCRLFMultilinePointerReadsOnlyFirstLine() throws {
    let base = TestScratch.caseDir.appendingPathComponent("crlf-ptr", isDirectory: true)
    let targetDir = try makeEmptyDir(base.appendingPathComponent("real-git"))
    let wt = try makeEmptyDir(base.appendingPathComponent("wt"))
    try Data("gitdir: \(targetDir.path)\r\nextra-line\r\n".utf8)
      .write(to: wt.appendingPathComponent(".git"))

    XCTAssertEqual(
      GitWorktreeOperationProbe.gitDir(worktreeAt: wt.path),
      (targetDir.path as NSString).standardizingPath)
    XCTAssertNil(GitWorktreeOperationProbe.trimmedFirstLine(of: "\r\n../..\n"))
    XCTAssertNil(GitWorktreeOperationProbe.trimmedFirstLine(of: "../..\r"), "LF なし末尾 CR は拒否")
    XCTAssertNil(
      GitWorktreeOperationProbe.parseGitDirPointer(from: "gitdir: /a\r", worktreeAt: wt.path),
      "LF なし末尾 CR の gitdir: は拒否")
  }

  /// `branch` は `HEAD` が symlink・FIFO・サイズ超過のときブロックせず `nil` を返す。
  func testBranchRejectsSymlinkFifoAndOversizedHead() throws {
    let base = try makeEmptyDir(
      TestScratch.caseDir.appendingPathComponent("head-safety", isDirectory: true))
    let line = "ref: refs/heads/feat\n"
    let realHead = base.appendingPathComponent("real-head")
    try Data(line.utf8).write(to: realHead)
    let padding = String(
      repeating: "x", count: GitWorktreeOperationProbe.maxPointerFileBytes - line.utf8.count + 1)

    let cases: [(String, (URL) throws -> Void)] = [
      (
        "symlink",
        { head in
          try FileManager.default.createSymbolicLink(
            atPath: head.path, withDestinationPath: realHead.path)
        }
      ),
      ("fifo", { head in XCTAssertEqual(mkfifo(head.path, 0o600), 0) }),
      ("oversized", { head in try Data((line + padding).utf8).write(to: head) }),
    ]
    for (label, install) in cases {
      let repo = try makeEmptyDir(base.appendingPathComponent("repo-\(label)"))
      let gitDir = try makeEmptyDir(repo.appendingPathComponent(".git"))
      try install(gitDir.appendingPathComponent("HEAD"))
      XCTAssertNil(GitWorktreeRoot.branch(at: repo.path), "\(label): HEAD を拒否")
    }
  }

  /// 空文字および NUL を含む worktree パスに対して `gitDir` は `nil` を返す。
  func testGitDirRejectsEmptyAndNulPaths() throws {
    let existing = try makeEmptyDir(
      TestScratch.caseDir.appendingPathComponent("nul-path", isDirectory: true))
    let nulPath = existing.path + "\0/ignored"

    XCTAssertNil(
      GitWorktreeOperationProbe.gitDir(worktreeAt: nulPath),
      "NUL を含むパスは拒否")
    let savedCwd = FileManager.default.currentDirectoryPath
    XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(existing.path))
    defer { _ = FileManager.default.changeCurrentDirectoryPath(savedCwd) }
    try FileManager.default.createDirectory(
      at: existing.appendingPathComponent(".git"), withIntermediateDirectories: true)
    XCTAssertNil(GitWorktreeOperationProbe.gitDir(worktreeAt: ""))
  }

  private func makeEmptyDir(_ url: URL) throws -> URL {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func assertRejectedDotGit(_ base: URL, name: String, data: Data) throws {
    let wt = try makeEmptyDir(base.appendingPathComponent(name))
    try data.write(to: wt.appendingPathComponent(".git"))
    XCTAssertNil(GitWorktreeOperationProbe.gitDir(worktreeAt: wt.path), "\(name) は拒否")
  }
}
